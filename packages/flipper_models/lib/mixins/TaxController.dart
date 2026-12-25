import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:flipper_services/proxy.dart';
import 'package:uuid/uuid.dart';
import 'package:flipper_models/helpers/deferred_sale_receipt_persist.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/signed_receipt_row.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:receipt/print.dart';
import 'package:flipper_models/helpers/escpos_receipt.dart';
import 'package:flipper_models/services/branch_document_settings_service.dart';
import 'package:flipper_services/builtin_printer/builtin_printer_service.dart';
import 'package:printing/printing.dart';

typedef ReceiptHandleResult = ({
  RwApiResponse response,
  Uint8List? bytes,
  Receipt? presentationReceipt,
  DeferredSaleReceiptPersist? deferredPersist,
});

bool _nonEmptyCustomerField(String? value) =>
    value != null && value.trim().isNotEmpty;

/// Loads [Customer] only when RRA receipt signing may need fields missing on
/// [transaction]. Skips Ditto/DB when [customer] is already provided or
/// denormalized transaction/box fields are sufficient.
Future<Customer?> resolveCustomerForReceipt({
  required ITransaction transaction,
  Customer? customer,
  String? purchaseCode,
}) async {
  if (customer != null) return customer;

  final customerId = transaction.customerId;
  if (customerId == null || customerId.isEmpty) return null;

  final hasName =
      _nonEmptyCustomerField(transaction.customerName) ||
      _nonEmptyCustomerField(TillFallbacks.current.customerName);
  final effectivePurchaseCode =
      purchaseCode ?? TillFallbacks.current.purchaseCode;
  final needsTinFromCustomer =
      _nonEmptyCustomerField(effectivePurchaseCode) &&
      !_nonEmptyCustomerField(transaction.customerTin);

  if (hasName && !needsTinFromCustomer) return null;

  try {
    final resolved = await ProxyService.getStrategy(
      Strategy.capella,
    ).customerById(customerId);
    talker.info('Resolved customer from id: ${resolved?.id}');
    return resolved;
  } catch (e) {
    talker.warning('Failed to resolve customer for id $customerId: $e');
    return null;
  }
}

/// The buyer TIN the store holds for [transaction]'s own sale, or null.
///
/// The sale in hand can be a stale object read before the customer was
/// attached, while the stored sale already carries the TIN (a TS sale for a
/// customer with a TIN printed a blank line). This reads the *sale's* TIN,
/// never the customer record: a sale linked to a customer after signing keeps
/// the TIN it was signed with (`LoanCustomerLinker`, includeTin: false). One
/// local read, no subscription, and it gives up after two seconds so a busy
/// Ditto never holds the sale back.
Future<String?> storedSaleCustomerTin(ITransaction transaction) async {
  final branchId = transaction.branchId;
  if (branchId == null || branchId.isEmpty) return null;
  try {
    final stored = await ProxyService.getStrategy(Strategy.capella)
        .getTransaction(branchId: branchId, id: transaction.id)
        .timeout(const Duration(seconds: 2));
    final tin = stored?.customerTin;
    return _nonEmptyCustomerField(tin) ? tin : null;
  } catch (e) {
    talker.warning('Stored sale TIN read failed for ${transaction.id}: $e');
    return null;
  }
}

/// Before signing: a sale whose in-memory copy has no buyer TIN takes the TIN
/// its stored copy holds ([storedSaleCustomerTin]).
///
/// RRA signs `transaction.customerTin` (`rraBuyerTinOf`), and the fiscal
/// receipt prints that same field ([signedReceiptCustomerTin]), so the request
/// and the receipt always carry one value. A failed or slow read leaves the
/// sale as it was.
Future<void> recoverSaleCustomerTinBeforeSigning(
  ITransaction transaction,
) async {
  if (_nonEmptyCustomerField(transaction.customerTin)) return;
  final stored = await storedSaleCustomerTin(transaction);
  if (stored != null) transaction.customerTin = stored;
}

/// The buyer TIN a fiscal receipt prints: exactly the one the sale was signed
/// with. A sale signed without a TIN prints none; nothing fills it in at print
/// time.
String? signedReceiptCustomerTin(ITransaction transaction) =>
    _nonEmptyCustomerField(transaction.customerTin)
    ? transaction.customerTin
    : null;

/// The buyer TIN a non-fiscal receipt prints. Nothing is signed, so: the
/// in-memory sale's copy, else the stored sale's, else the TIN of the customer
/// attached to the sale, else the cached box value. Each read gives up after
/// two seconds.
Future<String?> nonFiscalReceiptCustomerTin(ITransaction transaction) async {
  if (_nonEmptyCustomerField(transaction.customerTin)) {
    return transaction.customerTin;
  }
  final stored = await storedSaleCustomerTin(transaction);
  if (stored != null) return stored;
  final customerId = transaction.customerId;
  if (customerId != null && customerId.isNotEmpty) {
    try {
      final customer = (await Future.value(
        ProxyService.getStrategy(Strategy.capella).customers(id: customerId),
      ).timeout(const Duration(seconds: 2))).firstOrNull;
      if (_nonEmptyCustomerField(customer?.custTin)) return customer!.custTin;
    } catch (e) {
      talker.warning('Receipt customer TIN read failed for $customerId: $e');
    }
  }
  final cached = TillFallbacks.current.customerTin;
  return _nonEmptyCustomerField(cached) ? cached : null;
}

class TaxController<OBJ> {
  TaxController({this.object, Print? printer}) : _printer = printer ?? Print();

  /// Lays out and presents receipts; tests pass a fake.
  final Print _printer;

  OBJ? object;

  Future<ReceiptHandleResult> handleReceipt({
    bool skiGenerateRRAReceiptSignature = false,
    String? purchaseCode,
    void Function()? onSuccess,
    required FilterType filterType,

    /// When false, receipt metadata stays on [transaction] only until a later
    /// persistence pass (e.g. [markTransactionAsCompleted] with Capella).
    bool persistReceiptTransactionFields = true,
    bool skipPresentation = false,

    /// When true, the caller presents the receipt PDF itself (desktop/web
    /// printer picker) so receipt generation must not open or print it.
    bool deferPresentation = false,
    bool signOnly = false,
    bool presentationOnly = false,
    RwApiResponse? signedResponse,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceiptForPdf,
    Customer? customer,
  }) async {
    if (object is ITransaction) {
      ITransaction transaction = object as ITransaction;
      if (!presentationOnly) {
        customer = await resolveCustomerForReceipt(
          transaction: transaction,
          customer: customer,
          purchaseCode: purchaseCode,
        );
      }
      // Resolve phone number with normalization and null safety
      String? rawPhone =
          transaction.customerPhone ?? TillFallbacks.current.customerPhone;
      String? custMblNo;
      if (rawPhone != null) {
        // Remove non-digit characters and trim whitespace
        custMblNo = rawPhone.trim().replaceAll(RegExp(r'\D'), '');
      } else {
        custMblNo = null;
      }

      // Resolve customer name with fallback and whitespace guard
      var name =
          transaction.customerName ??
          TillFallbacks.current.customerName ??
          customer?.custNm ??
          '';
      name = name.trim();
      if (name.isEmpty) {
        name = 'Walk-in Customer';
      }
      String customerName = name;

      if (filterType == FilterType.CR) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            receiptType: TransactionReceptType.CR,
            transaction: transaction,
            originalInvoiceNumber: transaction.invoiceNumber,
            salesSttsCd: SalesSttsCd.approved,
            purchaseCode: purchaseCode,
            // sarTyCd: StockInOutType.stockMovementIn,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.NS) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            receiptType: TransactionReceptType.NS,
            transaction: transaction,
            salesSttsCd: SalesSttsCd.approved,
            sarTyCd: StockInOutType.sale,
            purchaseCode: purchaseCode,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.NR) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            purchaseCode: purchaseCode,
            receiptType: TransactionReceptType.NR,
            sarTyCd: StockInOutType.returnIn,
            transaction: transaction,
            originalInvoiceNumber: transaction.invoiceNumber,
            salesSttsCd: SalesSttsCd.refunded,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.TS) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            purchaseCode: purchaseCode,
            receiptType: TransactionReceptType.TS,
            transaction: transaction,
            salesSttsCd: SalesSttsCd.approved,
            sarTyCd: StockInOutType.sale,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.PS) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            purchaseCode: purchaseCode,
            receiptType: TransactionReceptType.PS,
            transaction: transaction,
            sarTyCd: StockInOutType.sale,
            salesSttsCd: SalesSttsCd.approved,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.TR) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            purchaseCode: purchaseCode,
            originalInvoiceNumber: transaction.invoiceNumber,
            receiptType: TransactionReceptType.TR,
            transaction: transaction,
            salesSttsCd: SalesSttsCd.refunded,
            sarTyCd: StockInOutType.returnIn,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      } else if (filterType == FilterType.CS) {
        try {
          return await printReceipt(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            purchaseCode: purchaseCode,
            receiptType: TransactionReceptType.CS,
            salesSttsCd: SalesSttsCd.approved,
            transaction: transaction,
            originalInvoiceNumber: transaction.invoiceNumber,
            skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
          );
        } catch (e) {
          rethrow;
        }
      }
    }
    throw Exception("Invalid action");
  }

  void handleNotificationMessaging(Object e) {
    String errorMessage = e.toString();
    int startIndex = errorMessage.indexOf(': ');
    if (startIndex != -1) {
      errorMessage = errorMessage.substring(startIndex + 2);
    }
    ProxyService.notie.sendData(errorMessage);
  }

  double calculateTotalTax(double tax, Configurations config) {
    final percentage = config.taxPercentage ?? 0;
    // For TT tax type, use the standard formula: (amount * rate) / (100 + rate)
    if (config.taxType == "TT") {
      return (tax * percentage) / (100 + percentage);
    }
    // For tax type B, use the specific 18/118 formula
    if (config.taxType == "B") {
      return (tax * 18) / 118;
    }
    // For other tax types, use the standard formula
    return (tax * percentage) / (100 + percentage);
  }

  /// Check if the current device is mobile
  bool get isMobileDevice {
    return !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  }

  /**
   * Prints a receipt for the given transaction.
   * 
   * On any device, if delegation is enabled and a target printer device is selected,
   * the transaction can be delegated instead of signing locally. Set
   * [allowDelegationFallback] to false when processing an incoming delegation on
   * the target device (e.g. CronService on desktop).
   * 
   * @params items - The list of transaction items. 
   * @params business - The business this transaction is for.
   * @params receiptType - The type of receipt to print.
   * @params transaction - The transaction to print a receipt for.
   */
  Future<ReceiptHandleResult> printReceipt({
    required String receiptType,
    required ITransaction transaction,
    String? purchaseCode,
    required String salesSttsCd,
    bool skiGenerateRRAReceiptSignature = false,
    int? originalInvoiceNumber,
    String? sarTyCd,
    List<TransactionItem>? items,
    String? custMblNo,
    required String customerName,
    Customer? customer,
    void Function()? onSuccess,
    bool persistReceiptTransactionFields = true,
    bool skipPresentation = false,
    bool deferPresentation = false,
    bool signOnly = false,
    bool presentationOnly = false,
    RwApiResponse? signedResponse,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceiptForPdf,

    /// When false, always sign/print locally (used when fulfilling a delegated job).
    bool allowDelegationFallback = true,
  }) async {
    // Before RRA is asked for anything (see checkSignOnlyReceiptType).
    if (signOnly) checkSignOnlyReceiptType(receiptType);

    // Use provided items or fetch transaction items
    List<TransactionItem> lineItems = transactionItems ?? items ?? [];

    if (lineItems.isEmpty) {
      try {
        lineItems = await ProxyService.getStrategy(Strategy.capella)
            .transactionItems(
              transactionId: transaction.id,
              branchId: (await ProxyService.getStrategy(
                Strategy.capella,
              ).activeBranch(branchId: ProxyService.box.getBranchId()!)).id,
              doneWithTransaction: false,
              active: true,
            );
      } catch (e) {
        talker.warning('Could not fetch transaction items: $e');
      }
    }

    if (lineItems.isEmpty) {
      throw Exception(
        'Cannot sign receipt: cart has no line items. '
        'Wait for the cart to finish saving and try again.',
      );
    }

    try {
      transaction.lastPaymentDate = DateTime.now();
      transaction.createdAt = DateTime.now();
      transaction.updatedAt = DateTime.now();

      RwApiResponse responses;
      Uint8List? bytes;

      if (presentationOnly) {
        if (signedResponse == null) {
          throw Exception('presentationOnly requires signedResponse');
        }
        responses = signedResponse;
        if (responses.resultCd == "000") {
          bytes = await _buildReceiptPdfBytes(
            responses: responses,
            transaction: transaction,
            transactionItems: lineItems,
            receiptType: receiptType,
            originalInvoiceNumber: originalInvoiceNumber,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: skipPresentation,
            deferPresentation: deferPresentation,
            presentationReceipt: presentationReceiptForPdf,
          );
        }
        return (
          response: responses,
          bytes: bytes,
          presentationReceipt: presentationReceiptForPdf,
          deferredPersist: null,
        );
      }

      if (!skiGenerateRRAReceiptSignature) {
        // A stale in-memory sale can lack the buyer TIN its stored copy
        // holds. Take it before signing, so RRA signs the TIN that prints.
        await recoverSaleCustomerTinBeforeSigning(transaction);
        final enableTransactionDelegation = ProxyService.box.readBool(
          key: 'enableTransactionDelegation',
        );
        try {
          // Exchanges sign on this device: the return and the new sale must
          // both be signed before the exchange is written (see
          // SaleExchangeService), which a delegated job cannot promise.
          if (allowDelegationFallback &&
              transaction.exchangeId == null &&
              enableTransactionDelegation != null &&
              enableTransactionDelegation &&
              ProxyService.box.selectedDelegationDeviceId() != null) {
            return await _handleDelegationFallback(
              transaction: transaction,
              receiptType: receiptType,
              purchaseCode: purchaseCode,
              salesSttsCd: salesSttsCd,
              originalInvoiceNumber: originalInvoiceNumber,
              sarTyCd: sarTyCd,
              transactionItems: lineItems,
              skiGenerateRRAReceiptSignature: skiGenerateRRAReceiptSignature,
              onSuccess: onSuccess,
            );
          }
          final signResult = await generateRRAReceiptSignature(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            transaction: transaction,
            receiptType: receiptType,
            salesSttsCd: salesSttsCd,
            originalInvoiceNumber: originalInvoiceNumber,
            purchaseCode: purchaseCode,
            sarTyCd: sarTyCd,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            transactionItems: lineItems,
            deferPostSignReceiptPersist: signOnly,
          );
          responses = signResult.response;

          if (signOnly) {
            return (
              response: responses,
              bytes: null,
              presentationReceipt: signResult.presentationReceipt,
              deferredPersist: signResult.deferredPersist,
            );
          }

          if (responses.resultCd == "000") {
            try {
              bytes = await _buildReceiptPdfBytes(
                responses: responses,
                transaction: transaction,
                transactionItems: lineItems,
                receiptType: receiptType,
                originalInvoiceNumber: originalInvoiceNumber,
                onSuccess: onSuccess,
                persistReceiptTransactionFields:
                    persistReceiptTransactionFields,
                skipPresentation: skipPresentation,
                deferPresentation: deferPresentation,
                presentationReceipt: signResult.presentationReceipt,
              );
            } catch (e, s) {
              // A copy or refund is signed and saved before it is printed:
              // reporting a print failure as a failed receipt made cashiers
              // try again and sign another one at RRA.
              if (!printFailureFollowsSigning(receiptType)) rethrow;
              talker.error('$receiptType signed but not printed: $e', s);
              throw ReceiptSignedNotPrintedException(
                receiptType: receiptType,
                cause: e,
                response: responses,
                receipt: signResult.presentationReceipt,
              );
            }
            return (
              response: responses,
              bytes: bytes,
              presentationReceipt: signResult.presentationReceipt,
              deferredPersist: signResult.deferredPersist,
            );
          }
          throw Exception("Invalid action");
        } catch (e) {
          rethrow;
        }
      }
      throw Exception("invalid action");
    } catch (e) {
      rethrow;
    }
  }

  Future<Uint8List?> _buildReceiptPdfBytes({
    required RwApiResponse responses,
    required ITransaction transaction,
    required List<TransactionItem> transactionItems,
    required String receiptType,
    int? originalInvoiceNumber,
    void Function()? onSuccess,
    bool persistReceiptTransactionFields = true,
    bool skipPresentation = false,
    bool deferPresentation = false,
    Receipt? presentationReceipt,
  }) async {
    Business? business = await ProxyService.getStrategy(
      Strategy.capella,
    ).getBusiness(businessId: ProxyService.box.getBusinessId()!);
    final ebm = await ProxyService.getStrategy(
      Strategy.capella,
    ).ebm(branchId: ProxyService.box.getBranchId()!);
    // A copy or refund prints the receipt signed for its own row. Looked up by
    // [transaction] (the sale) it would print the sale's signature as a copy.
    final receipt =
        presentationReceipt ??
        (printFailureFollowsSigning(receiptType)
            ? null
            : await ProxyService.getStrategy(
                Strategy.capella,
              ).getReceipt(transactionId: transaction.id));
    if (receipt == null) {
      throw Exception(
        'Receipt not found for transaction ${transaction.id}. '
        'Deferred persist may still be in progress.',
      );
    }

    double totalB = 0;
    double totalC = 0;
    double totalA = 0;
    double totalD = 0;
    double totalTT = 0;
    double totalDiscount = 0;

    for (final item in transactionItems) {
      var discountedPrice = item.price;
      if (item.dcRt != 0) {
        discountedPrice = item.price * (1 - item.dcRt! / 100);
        totalDiscount += (item.price - discountedPrice) * item.qty;
      }
      final itemTotal = discountedPrice * item.qty;
      switch (item.taxTyCd) {
        case "B":
          totalB += itemTotal;
        case "C":
          totalC += itemTotal;
        case "A":
          totalA += itemTotal;
        case "D":
          totalD += itemTotal;
        case "TT":
          totalTT += itemTotal;
      }
    }

    final taxConfigTaxB = await ProxyService.getStrategy(
      Strategy.capella,
    ).getByTaxType(taxtype: "B");
    final taxConfigTaxA = await ProxyService.getStrategy(
      Strategy.capella,
    ).getByTaxType(taxtype: "A");
    final taxConfigTaxC = await ProxyService.getStrategy(
      Strategy.capella,
    ).getByTaxType(taxtype: "C");
    final taxConfigTaxD = await ProxyService.getStrategy(
      Strategy.capella,
    ).getByTaxType(taxtype: "D");
    final taxConfigTaxTT = await ProxyService.getStrategy(
      Strategy.capella,
    ).getByTaxType(taxtype: "TT");

    Uint8List? bytes;
    final paymentTypes = await ProxyService.getStrategy(
      Strategy.capella,
    ).getPaymentType(transactionId: transaction.id);

    var customerNameForPrint =
        transaction.customerName ?? TillFallbacks.current.customerName ?? '';
    customerNameForPrint = customerNameForPrint.trim();
    if (customerNameForPrint.isEmpty) {
      customerNameForPrint = 'Walk-in Customer';
    }

    final customerPhone = (transaction.customerPhone?.isNotEmpty ?? false)
        ? transaction.customerPhone
        : TillFallbacks.current.customerPhone;
    // Exactly the TIN RRA signed (see recoverSaleCustomerTinBeforeSigning).
    final customerTin = signedReceiptCustomerTin(transaction);
    final timeFromServer =
        responses.data?.vsdcRcptPbctDate?.toCompactDateTime() ??
        receipt.timeReceivedFromserver!;
    final totalTax = ebm!.vatEnabled == true
        ? (totalB * 18 / 118).toStringAsFixed(2)
        : 0.toStringAsFixed(2);
    final printOnBuiltin = _printsOnBuiltinPrinter(
      skipPresentation: skipPresentation,
      deferPresentation: deferPresentation,
    );
    // Tax Settings → Receipt header: the branch's own phone, email and welcome
    // line, falling back to the business's details.
    final header = BranchDocumentSettingsService.current();
    final receiptTel = header.receiptPhoneOr(business?.phoneNumber);
    final receiptEmail = header.receiptEmailOr(business?.email);

    await _printer.print(
      vatEnabled: ebm.vatEnabled ?? false,
      taxTT: totalTT,
      totalTaxTT: calculateTotalTax(totalTT, taxConfigTaxTT!),
      customerPhone: customerPhone,
      totalDiscount: totalDiscount,
      whenCreated: receipt.whenCreated!,
      timeFromServer: timeFromServer,
      taxB: totalB,
      taxC: totalC,
      taxA: totalA,
      taxD: totalD,
      grandTotal: transaction.subTotal!,
      totalTaxA: calculateTotalTax(totalA, taxConfigTaxA!),
      totalTaxB: calculateTotalTax(totalB, taxConfigTaxB!),
      totalTaxC: calculateTotalTax(totalC, taxConfigTaxC!),
      totalTaxD: calculateTotalTax(totalD, taxConfigTaxD!),
      currencySymbol: "RW",
      originalInvoiceNumber: originalInvoiceNumber,
      transaction: transaction,
      // The PDF belongs to the row its receipt was signed for: a copy's must
      // not replace the sale's stored receipt.
      storageTransactionId: receipt.transactionId ?? transaction.id,
      totalTax: totalTax,
      items: transactionItems,
      cash: transaction.subTotal!,
      // A credit / part-paid sale is receipted for the full amount, and its
      // cashReceived can still be null at signing time — never bang it.
      received: transaction.cashReceived ?? 0,
      payMode: receiptPayMode(paymentTypes, transaction),
      mrc: receipt.mrcNo ?? "",
      internalData: receipt.intrlData ?? "",
      receiptQrCode: receipt.qrCode ?? "",
      receiptSignature: receipt.rcptSign ?? "",
      cashierName: business!.name!,
      sdcId: receipt.sdcId ?? "",
      invoiceNum: receipt.invcNo!,
      rcptNo: receipt.rcptNo ?? 0,
      totRcptNo: receipt.totRcptNo ?? 0,
      brandName: business.name!,
      brandAddress: business.adrs ?? "",
      brandTel: receiptTel,
      brandTIN: (ebm.tinNumber).toString(),
      brandDescription: business.name!,
      brandFooter: business.name!,
      emails: [business.email ?? ""],
      brandEmail: receiptEmail,
      welcomeMessage: header.receiptWelcomeLine,
      customerTin: customerTin,
      receiptType: receiptType,
      customerName: customerNameForPrint,
      printCallback: (Uint8List data) {
        bytes = data;
        onSuccess?.call();
      },
      skipPresentation: skipPresentation,
      deferPresentation: deferPresentation || printOnBuiltin,
    );

    final builtin = BuiltinPrinterService.instance;
    await _attachEscPos(
      bytes,
      printNow: printOnBuiltin,
      build: () => EscPosReceipt(
        items: transactionItems,
        receiptType: receiptType,
        vatEnabled: ebm.vatEnabled ?? false,
        totalDiscount: totalDiscount,
        taxA: totalA,
        totalTax: totalTax,
        brandName: business.name!,
        brandAddress: business.adrs ?? "",
        brandTel: receiptTel,
        brandTIN: (ebm.tinNumber).toString(),
        brandEmail: receiptEmail,
        welcomeMessage: header.receiptWelcomeLine,
        customerName: customerNameForPrint,
        customerTin: customerTin,
        customerPhone: customerPhone,
        originalInvoiceNumber: originalInvoiceNumber,
        paymentTypeCode: TillFallbacks.current.paymentTypeCode,
        invoiceNum: receipt.invcNo!,
        saleDate: transaction.lastTouched,
        whenCreated: receipt.whenCreated!,
        timeFromServer: timeFromServer,
        sdcId: receipt.sdcId ?? "",
        rcptNo: receipt.rcptNo ?? 0,
        totRcptNo: receipt.totRcptNo ?? 0,
        internalData: receipt.intrlData ?? "",
        receiptSignature: receipt.rcptSign ?? "",
        receiptQrCode: receipt.qrCode ?? "",
        mrc: builtin.resolveMrc(receipt.mrcNo ?? ""),
        logo: builtin.receiptLogo(),
        qrMode: builtin.qrMode,
      ),
    );

    transaction.receiptPrinted = true;
    if (persistReceiptTransactionFields) {
      try {
        await ProxyService.getStrategy(Strategy.capella).updateTransaction(
          transactionId: transaction.id,
          receiptPrinted: true,
        );
      } catch (e, s) {
        // The receipt has printed: for a copy or refund this must not read as
        // "did not print" (see ReceiptSignedNotPrintedException).
        if (!printFailureFollowsSigning(receiptType)) rethrow;
        talker.error('$receiptType printed, but not marked printed: $e', s);
      }
    }
    return bytes;
  }

  /// Builds and prints a plain (non-fiscal) receipt for branches that are not
  /// EBM-registered. Unlike [_buildReceiptPdfBytes], this never calls the RRA
  /// tax service, never touches [Ebm]/[Receipt] records or counters, and omits
  /// SDC info, QR code, receipt signature and MRC from the printed page.
  Future<Uint8List?> buildNonFiscalReceiptPdfBytes({
    required ITransaction transaction,
    required List<TransactionItem> transactionItems,
    void Function()? onSuccess,

    /// When true, the caller presents the receipt PDF itself (desktop/web
    /// printer picker) so this build must not open or print it.
    bool deferPresentation = false,
  }) async {
    final businessId = ProxyService.box.getBusinessId();
    if (businessId == null) return null;

    final business = await ProxyService.getStrategy(
      Strategy.capella,
    ).getBusiness(businessId: businessId);
    if (business == null) return null;

    final paymentTypes = await ProxyService.getStrategy(
      Strategy.capella,
    ).getPaymentType(transactionId: transaction.id);

    var customerNameForPrint =
        transaction.customerName ?? TillFallbacks.current.customerName ?? '';
    customerNameForPrint = customerNameForPrint.trim();
    if (customerNameForPrint.isEmpty) {
      customerNameForPrint = 'Walk-in Customer';
    }

    final customerPhone = (transaction.customerPhone?.isNotEmpty ?? false)
        ? transaction.customerPhone
        : TillFallbacks.current.customerPhone;
    final customerTin = await nonFiscalReceiptCustomerTin(transaction);
    final whenCreated = transaction.lastPaymentDate ?? DateTime.now();
    final header = BranchDocumentSettingsService.current();
    final receiptTel = header.receiptPhoneOr(business.phoneNumber);
    final receiptEmail = header.receiptEmailOr(business.email);
    final printOnBuiltin = _printsOnBuiltinPrinter(
      skipPresentation: false,
      deferPresentation: deferPresentation,
    );

    Uint8List? bytes;
    await _printer.print(
      vatEnabled: false,
      taxTT: 0,
      totalTaxTT: 0,
      customerPhone: customerPhone,
      totalDiscount: 0,
      whenCreated: whenCreated,
      timeFromServer: whenCreated,
      taxB: 0,
      taxC: 0,
      taxA: 0,
      taxD: 0,
      grandTotal: transaction.subTotal ?? 0,
      totalTaxA: 0,
      totalTaxB: 0,
      totalTaxC: 0,
      totalTaxD: 0,
      currencySymbol: "RW",
      transaction: transaction,
      totalTax: 0.toStringAsFixed(2),
      items: transactionItems,
      cash: transaction.subTotal ?? 0,
      received: transaction.cashReceived ?? 0,
      payMode: receiptPayMode(paymentTypes, transaction),
      mrc: "",
      internalData: "",
      receiptQrCode: "",
      receiptSignature: "",
      cashierName: business.name ?? "",
      sdcId: "",
      invoiceNum: 0,
      rcptNo: 0,
      totRcptNo: 0,
      brandName: business.name ?? "",
      brandAddress: business.adrs ?? "",
      brandTel: receiptTel,
      brandTIN: business.tinNumber?.toString() ?? "",
      brandDescription: business.name ?? "",
      brandFooter: business.name ?? "",
      emails: [business.email ?? ""],
      brandEmail: receiptEmail,
      welcomeMessage: header.receiptWelcomeLine,
      customerTin: customerTin,
      receiptType: TransactionReceptType.NS,
      customerName: customerNameForPrint,
      isFiscalReceipt: false,
      printCallback: (Uint8List data) {
        bytes = data;
        onSuccess?.call();
      },
      skipPresentation: false,
      deferPresentation: deferPresentation || printOnBuiltin,
    );

    final builtin = BuiltinPrinterService.instance;
    await _attachEscPos(
      bytes,
      printNow: printOnBuiltin,
      build: () => EscPosReceipt(
        items: transactionItems,
        receiptType: TransactionReceptType.NS,
        vatEnabled: false,
        totalDiscount: 0,
        taxA: 0,
        totalTax: 0.toStringAsFixed(2),
        brandName: business.name ?? "",
        brandAddress: business.adrs ?? "",
        brandTel: receiptTel,
        brandTIN: business.tinNumber?.toString() ?? "",
        brandEmail: receiptEmail,
        welcomeMessage: header.receiptWelcomeLine,
        customerName: customerNameForPrint,
        customerTin: customerTin,
        customerPhone: customerPhone,
        paymentTypeCode: TillFallbacks.current.paymentTypeCode,
        invoiceNum: 0,
        saleDate: transaction.lastTouched,
        whenCreated: whenCreated,
        isFiscalReceipt: false,
        logo: builtin.receiptLogo(),
      ),
    );

    transaction.receiptPrinted = true;
    await ProxyService.getStrategy(
      Strategy.capella,
    ).updateTransaction(transactionId: transaction.id, receiptPrinted: true);
    return bytes;
  }

  /// Windows tills render every roll receipt for the built-in thermal
  /// printer too. A4 receipts stay on the Windows printer.
  bool get _rendersEscPos =>
      !kIsWeb &&
      Platform.isWindows &&
      !BuiltinPrinterService.instance.receiptsUseA4;

  /// True when the receipt package would present this receipt itself (copy
  /// reprints, delegated jobs) but the till has a built-in printer: it is
  /// printed there instead of on the first Windows printer.
  bool _printsOnBuiltinPrinter({
    required bool skipPresentation,
    required bool deferPresentation,
  }) =>
      _rendersEscPos &&
      !skipPresentation &&
      !deferPresentation &&
      BuiltinPrinterService.instance.savedTarget != null;

  /// Attaches the 58 mm ESC/POS rendering to the receipt [pdf] (see
  /// [receiptEscPos]) and, when [printNow], prints it on the built-in printer,
  /// falling back to the Windows print dialog. Never fails the receipt.
  Future<void> _attachEscPos(
    Uint8List? pdf, {
    required bool printNow,
    required EscPosReceipt Function() build,
  }) async {
    if (pdf == null || !_rendersEscPos) return;
    Uint8List escpos;
    try {
      escpos = build().build();
      receiptEscPos[pdf] = escpos;
    } catch (e, s) {
      talker.error('[builtin_printer] could not lay out the receipt: $e', s);
      if (printNow) await Printing.layoutPdf(onLayout: (_) async => pdf);
      return;
    }
    if (printNow && !await BuiltinPrinterService.instance.tryPrint(escpos)) {
      await Printing.layoutPdf(onLayout: (_) async => pdf);
    }
  }

  /**
   * Generates a receipt signature by calling the EBM API, updates the receipt
   * counter, and saves the receipt to the local database.
   * 
   * @param items - List of transaction items 
   * @param business - The business object
   * @param receiptType - Type of receipt (e.g. 'SALES')
   * @param transaction - The transaction object
  */
  Future<
    ({
      RwApiResponse response,
      Receipt? presentationReceipt,
      DeferredSaleReceiptPersist? deferredPersist,
    })
  >
  generateRRAReceiptSignature({
    required String receiptType,
    required ITransaction transaction,
    String? purchaseCode,
    required String salesSttsCd,
    int? originalInvoiceNumber,
    String? sarTyCd,
    String? custMblNo,
    required String customerName,
    Customer? customer,
    bool persistReceiptTransactionFields = true,
    List<TransactionItem>? transactionItems,
    bool deferPostSignReceiptPersist = false,

    /// Runs as soon as RRA has signed, before anything is saved here.
    Future<void> Function(RwApiResponse signed)? onSigned,

    /// RRA's reply from before a restart: saves it without asking RRA again.
    RwApiResponse? alreadySigned,

    /// Id for a copy's or refund's own row; see [signedReceiptRow].
    String? signedRowId,
  }) async {
    Receipt? presentationReceipt;
    DeferredSaleReceiptPersist? deferredPersist;
    try {
      String branchId = ProxyService.box.getBranchId()!;
      List<brick.Counter> counters =
          await ProxyService.getStrategy(Strategy.capella).getCounters(
            branchId: ProxyService.box.getBranchId()!,
            fetchRemote: deferPostSignReceiptPersist
                ? false
                : kIsWeb || !Platform.isWindows,
          );
      // Determine the highest invoice number across all counters and use that
      // when assigning invoiceNumber. We still pass the specific `counter`
      // instance to the external tax service, but persist the highest value
      // as the invoiceNumber so it reflects the latest counter globally.
      final int highestInvcNo = counters.fold<int>(
        0,
        (prev, c) => math.max(prev, c.invcNo ?? 0),
      );

      if (counters.isEmpty) {
        throw Exception(
          'Counter not found for receiptType: $receiptType, branchId: $branchId. Counter must be properly initialized.',
        );
      }

      /// check if counter.curRcptNo or counter.totRcptNo is zero increment it first

      // increment the counter before we pass it in
      // this is because if we don't then the EBM counter will give us the

      Ebm? ebm = await ProxyService.getStrategy(
        Strategy.capella,
      ).ebm(branchId: ProxyService.box.getBranchId()!);
      DateTime now = DateTime.now();

      String? serverUrl =
          ebm?.taxServerUrl ?? await ProxyService.box.getServerUrl();
      final enableTransactionDelegation = ProxyService.box.readBool(
        key: 'enableTransactionDelegation',
      );

      if (vsdcIsRemote &&
          (enableTransactionDelegation == null ||
              !enableTransactionDelegation)) {
        serverUrl = pickTaxServerUrl(
          serverUrl,
          ebm?.remoteServerUrl,
          useRemote: true,
        );
      }

      if (alreadySigned == null &&
          (serverUrl == null || serverUrl.trim().isEmpty)) {
        throw Exception(
          'Tax server URL not configured for branch $branchId. '
          'Set EBM tax server URL in branch settings.',
        );
      }

      RwApiResponse receiptSignature =
          alreadySigned ??
          await ProxyService.tax.generateReceiptSignature(
            custMblNo: custMblNo,
            customerName: customerName,
            customer: customer,
            transaction: transaction,
            receiptType: receiptType,
            salesSttsCd: salesSttsCd,
            originalInvoiceNumber: originalInvoiceNumber,
            URI: serverUrl!,
            purchaseCode: purchaseCode,
            timeToUser: now,
            sarTyCd: sarTyCd,
            preloadedItems: transactionItems,
            deferStockSync: deferPostSignReceiptPersist,
          );

      if (receiptSignature.resultCd != "000" ||
          (transaction.isExpense ?? false)) {
        return (
          response: receiptSignature,
          presentationReceipt: presentationReceipt,
          deferredPersist: deferredPersist,
        );
      }

      if (alreadySigned == null) await onSigned?.call(receiptSignature);

      // RRA has signed it. A copy or refund that then fails to save here was
      // reported as a failed receipt, and trying again signed a second one
      // (and restored a refund's stock twice). For those, a failing step is
      // kept and the rest still run, then it is reported as signed.
      final signedRow = printFailureFollowsSigning(receiptType);
      final usedInvcNo = receiptSignature.usedInvcNo ?? highestInvcNo;
      final receiptNumber =
          "${receiptSignature.data?.rcptNo}/${receiptSignature.data?.totRcptNo}";
      // Convert the date string to DateTime first, then format it properly
      final dateTime = receiptSignature.data?.vsdcRcptPbctDate
          ?.toCompactDateTime();
      final formattedDate = dateTime != null
          ? dateTime.toFormattedDateTime()
          : "";
      final qrCode = generateQRCode(
        formattedDate,
        receiptSignature,
        receiptType: receiptType,
        whenCreated: formattedDate,
      );
      Object? afterSigningError;
      Future<void> afterSigning(Future<void> Function() step) async {
        if (!signedRow) return step();
        try {
          await step();
        } catch (e, s) {
          afterSigningError ??= e;
          talker.error('$receiptType signed, but saving it failed: $e', s);
        }
      }

      // The row this signature belongs to: the sale itself, or the new row of
      // a copy or refund. A copy saved under the sale replaced the sale's own
      // receipt (number, signature, QR) with the copy's.
      ITransaction receiptRow = transaction;
      // What RRA signed, in memory, for the row it belongs to.
      Receipt signedReceipt() => buildPresentationReceipt(
        receiptSignature: receiptSignature,
        transaction: receiptRow,
        qrCode: qrCode,
        highestInvcNo: usedInvcNo,
        receiptNumber: receiptNumber,
        whenCreated: now,
        receiptType: receiptType,
      );
      try {
        /// update transaction with receipt number and total receipt number
        if (receiptType == "NR" && transaction.exchangeId != null) {
          // Item exchange return: [transaction] already IS the return
          // transaction (its own id, only the returned lines, its own totals),
          // built and persisted by SaleExchangeService after this returns.
          // Only record what RRA assigned; never copy the original's lines.
          transaction.receiptType = receiptType;
          transaction.receiptNumber = usedInvcNo;
          transaction.totalReceiptNumber = usedInvcNo;
          transaction.invoiceNumber = usedInvcNo;
          transaction.ebmSynced = true;
        } else if (receiptType == "CR" ||
            receiptType == "NR" ||
            receiptType == "TR" ||
            receiptType == "CS") {
          final newTransaction = signedReceiptRow(
            sale: transaction,
            receiptType: receiptType,
            usedInvcNo: usedInvcNo,
            rowId: signedRowId,
          );
          // Lines first, then the row: adding a line to a row that already
          // exists also adds its amount to the row's subTotal, which is the
          // sale's full total here, so every copy and refund was saved at
          // twice the sale (the exchange return writes lines first too).
          // The row is written even if a line fails: RRA has already signed
          // this receipt.
          await afterSigning(() async {
            //query item and re-assign
            final List<TransactionItem> stored =
                await ProxyService.getStrategy(
                  Strategy.capella,
                ).transactionItems(
                  branchId: (await ProxyService.getStrategy(
                    Strategy.capella,
                  ).activeBranch(branchId: ProxyService.box.getBranchId()!)).id,
                  transactionId: transaction.id,
                );
            // A delegated copy can get here before the sale's own lines do.
            final items = stored.isEmpty && signedRowId != null
                ? (transactionItems ?? const <TransactionItem>[])
                : stored;
            // copy TransactionItem
            for (TransactionItem item in items) {
              final copy = item.copyWith(
                // Saved again after a restart, it replaces the first try.
                id: signedRowId == null
                    ? const Uuid().v4()
                    : const Uuid().v5(signedRowId, item.id),
                name: item.name,
                transactionId: newTransaction.id, // Update transactionId
                variantId: item.variantId,
              );
              // get variant
              Variant? variant = await ProxyService.getStrategy(
                Strategy.capella,
              ).getVariant(id: item.variantId);

              await ProxyService.getStrategy(
                Strategy.capella,
              ).addTransactionItem(
                transaction: newTransaction,
                item: copy,
                ignoreForReport: true,
                variation: variant,
                partOfComposite: item.partOfComposite ?? false,
                lastTouched: item.lastTouched ?? DateTime.now().toUtc(),
                discount: item.discount.toDouble(),
                compositePrice: item.compositePrice?.toDouble() ?? 0.0,
                quantity: item.qty.toDouble(),
                currentStock: item.remainingStock?.toDouble() ?? 0,
                name: item.name,
                amountTotal: item.totAmt?.toDouble() ?? 0.0,
              );
            }
          });
          await afterSigning(() async {
            await ProxyService.getStrategy(
              Strategy.capella,
            ).addTransaction(transaction: newTransaction);
          });
          receiptRow = newTransaction;
        } else if (receiptType == "NS" ||
            receiptType == "TS" ||
            receiptType == "PS") {
          transaction.receiptType = receiptType;
          transaction.sarNo = usedInvcNo.toString();
          transaction.receiptNumber = usedInvcNo;
          transaction.totalReceiptNumber = usedInvcNo;
          transaction.invoiceNumber = transaction.invoiceNumber ?? usedInvcNo;
          if (persistReceiptTransactionFields) {
            await ProxyService.getStrategy(Strategy.capella).updateTransaction(
              transaction: transaction,
              receiptType: receiptType,
              sarNo: usedInvcNo.toString(),
              receiptNumber: usedInvcNo,
              totalReceiptNumber: usedInvcNo,
              invoiceNumber: transaction.invoiceNumber ?? usedInvcNo,
              isProformaMode: ProxyService.box.isProformaMode(),
              isTrainingMode: ProxyService.box.isTrainingMode(),
            );
          }
        }

        if (deferPostSignReceiptPersist) {
          // In-memory fields for post-sale RRA stock sync (deferred persist path).
          transaction.invoiceNumber = transaction.invoiceNumber ?? usedInvcNo;
          transaction.receiptNumber = transaction.receiptNumber ?? usedInvcNo;
          transaction.totalReceiptNumber =
              transaction.totalReceiptNumber ?? usedInvcNo;
          presentationReceipt = signedReceipt();
          deferredPersist = DeferredSaleReceiptPersist(
            receiptSignature: receiptSignature,
            transaction: transaction,
            qrCode: qrCode,
            highestInvcNo: usedInvcNo,
            consumedInvcNo: usedInvcNo,
            receiptNumber: receiptNumber,
            whenCreated: now,
            counters: counters,
            receiptType: receiptType,
          );
        } else {
          await afterSigning(() async {
            final saved = await saveReceipt(
              receiptSignature,
              receiptRow,
              qrCode,
              usedInvcNo,
              receiptNumber,
              whenCreated: now,
              invoiceNumber: usedInvcNo,
            );
            // A copy or refund (an exchange return too) prints the receipt
            // signed for its own row, never one looked up by the sale's id.
            if (signedRow) presentationReceipt = saved ?? signedReceipt();
          });

          /// Ensure all counters of the same branch are synchronized
          await afterSigning(
            () => ProxyService.getStrategy(Strategy.capella).updateCounters(
              counters: counters,
              receiptSignature: receiptSignature,
              consumedInvcNo: usedInvcNo,
            ),
          );
        }
      } catch (e, s) {
        if (!signedRow) rethrow;
        afterSigningError ??= e;
        talker.error('$receiptType signed, but saving it failed: $e', s);
      }
      final savingError = afterSigningError;
      if (savingError != null) {
        throw ReceiptSignedNotPrintedException(
          receiptType: receiptType,
          cause: savingError,
          response: receiptSignature,
          // What Print again prints: the receipt may not be stored.
          receipt: presentationReceipt ?? signedReceipt(),
        );
      }
      return (
        response: receiptSignature,
        presentationReceipt: presentationReceipt,
        deferredPersist: deferredPersist,
      );
    } catch (e, s) {
      talker.info(e);
      talker.error(s);
      rethrow;
    }
  }

  Future<Receipt?> saveReceipt(
    RwApiResponse receiptSignature,
    ITransaction transaction,
    String qrCode,
    int highestInvcNo,
    String receiptType, {
    required DateTime whenCreated,
    required int invoiceNumber,
    bool skipDittoSync = false,
  }) async {
    try {
      return await ProxyService.getStrategy(Strategy.capella).createReceipt(
        signature: receiptSignature,
        transaction: transaction,
        qrCode: qrCode,
        timeReceivedFromserver: receiptSignature.data!.vsdcRcptPbctDate!,
        highestInvcNo: highestInvcNo,
        receiptType: receiptType,
        whenCreated: whenCreated,
        invoiceNumber: invoiceNumber,
        skipDittoSync: skipDittoSync,
      );
    } catch (e) {
      rethrow;
    }
  }

  String generateQRCode(
    String formattedDate,
    RwApiResponse receiptSignature, {
    required String receiptType,
    required String whenCreated,
  }) {
    // No need to parse the date again, we already have it formatted correctly

    final data = receiptSignature.data;
    if (data == null) {
      return '';
    }

    final qrCodeParts = [
      formattedDate, // Already formatted without seconds
      data.sdcId ?? 'N/A',
      '${data.rcptNo ?? 'N/A'}/${data.totRcptNo ?? 'N/A'}/$receiptType',
      data.intrlData ?? 'N/A',
      data.rcptSign ?? 'N/A',
    ];

    return qrCodeParts.join('#');
  }

  /// Handles delegation when local receipt signing should be skipped.
  ///
  /// Mobile or desktop can delegate to another device when delegation is enabled
  /// and a target device is selected. Not used when fulfilling an incoming job
  /// ([allowDelegationFallback] is false on [printReceipt]).
  Future<ReceiptHandleResult> _handleDelegationFallback({
    required ITransaction transaction,
    required String receiptType,
    String? purchaseCode,
    required String salesSttsCd,
    int? originalInvoiceNumber,
    String? sarTyCd,
    required List<TransactionItem> transactionItems,
    required bool skiGenerateRRAReceiptSignature,
    void Function()? onSuccess,
  }) async {
    final enableTransactionDelegation = ProxyService.box.readBool(
      key: 'enableTransactionDelegation',
    );
    if (enableTransactionDelegation != null &&
        enableTransactionDelegation &&
        ProxyService.box.selectedDelegationDeviceId() != null &&
        !skiGenerateRRAReceiptSignature) {
      try {
        if (transactionItems.isEmpty) {
          throw Exception(
            'Cannot delegate: cart has no line items to send to the printer device.',
          );
        }

        final till = TillFallbacks.current;
        final itemSnapshots = <Map<String, dynamic>>[];
        for (final item in transactionItems) {
          itemSnapshots.add(
            await TransactionItemDittoAdapter.instance.toDittoDocument(item),
          );
        }
        final transactionSnapshot = await ITransactionDittoAdapter.instance
            .toDittoDocument(transaction);

        await ProxyService.getStrategy(Strategy.capella).createDelegation(
          transactionId: transaction.id,
          branchId: transaction.branchId!,
          selectedDelegationDeviceId: ProxyService.box
              .selectedDelegationDeviceId(),
          receiptType: receiptType,
          customerName: transaction.customerName,
          customerTin: transaction.customerTin,
          customerBhfId: transaction.customerBhfId,
          isAutoPrint: ProxyService.box.isAutoPrintEnabled(),
          subTotal: transaction.subTotal,
          paymentType: transaction.paymentType,
          additionalData: {
            'salesSttsCd': salesSttsCd,
            'purchaseCode': purchaseCode,
            'originalInvoiceNumber': originalInvoiceNumber,
            'sarTyCd': sarTyCd,
            'businessId': ProxyService.box.getBusinessId(),
            'items': transactionItems.map((item) => item.id).toList(),
            'itemSnapshots': itemSnapshots,
            'transactionSnapshot': transactionSnapshot,
            // What this till would have used; the other one serves someone
            // else.
            'till': TillFallbacks(
              customerName: till.customerName,
              customerPhone: till.customerPhone,
              customerTin: till.customerTin,
              purchaseCode: till.purchaseCode,
              refundReason: till.refundReason,
              paymentTypeCode: till.paymentTypeCode,
            ).toJson(),
            'senderCompletesSale': true,
          },
        );

        /// return dummy data
        Uint8List? bytes;
        onSuccess?.call();
        return (
          response: RwApiResponse(
            resultCd: "000",
            resultMsg: "Delegated",
            delegated: true,
          ),
          bytes: bytes,
          presentationReceipt: null,
          deferredPersist: null,
        );
      } catch (delegationError) {
        throw delegationError;
      }
    }
    throw "Invalid action";
  }
}

/// The tender printed on a receipt: the latest payment row, else the sale's
/// own [ITransaction.paymentType].
///
/// Bar and hotel file and print the receipt before their payment rows are
/// written, so the rows are still empty then; falling straight back to CASH
/// printed every MoMo and card table as a cash sale.
String receiptPayMode(
  List<TransactionPaymentRecord> paymentTypes,
  ITransaction transaction,
) {
  final method = paymentTypes.isNotEmpty
      ? paymentTypes.last.paymentMethod
      : transaction.paymentType;
  return (method == null || method.trim().isEmpty ? 'CASH' : method)
      .toPaymentType();
}
