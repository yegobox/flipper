import 'dart:async';

import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/sale_completion_helpers.dart';
import 'package:flipper_models/helpers/deferred_sale_receipt_persist.dart';
import 'package:flipper_models/helpers/sale_completion_trace.dart';
import 'package:flipper_models/helpers/sale_completion_collect.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/sale_line_pricing.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/digital_receipt_service.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/proxy.dart';
import 'dart:io';
import 'package:flutter/foundation.dart' hide Category;
import 'package:talker_flutter/talker_flutter.dart';
import 'package:printing/printing.dart';
import 'package:pdf/pdf.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flipper_models/helpers/desktop_pdf_open.dart';
import 'package:flipper_models/helpers/receipt_pdf_filename.dart';
import 'package:flipper_models/helpers/receipt_printer_autoselect.dart';
import 'package:flipper_services/builtin_printer/builtin_printer_service.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:flipper_models/widgets/printer_picker_dialog.dart';
import 'package:universal_platform/universal_platform.dart';

// adjust if needed

/// The OS print spooler can block indefinitely on an offline or wedged printer,
/// and on the purchase-code path `printing()` is awaited *before* the sale is
/// completed — so a stuck printer froze the till with a full cart and a
/// spinning Pay button. This bounds it (listing printers is bounded by
/// [printerListTimeout]); a receipt is reprintable, a stuck till is not.
const Duration _printerSubmitTimeout = Duration(seconds: 30);

mixin TransactionMixinOld {
  final KeyPadService keypad = getIt<KeyPadService>();

  final talker = Talker();

  Future<void> _awaitPossibleFuture(dynamic result) async {
    if (result is Future) await result;
  }

  Future<RwApiResponse> finalizePayment({
    String? purchaseCode,
    required String paymentType,
    required ITransaction transaction,
    String? categoryId,
    required String transactionType,
    required double amount,
    required BuildContext context,
    required GlobalKey<FormState> formKey,
    required TextEditingController customerNameController,
    required Function onComplete,
    required TextEditingController countryCodeController,
    void Function()? onSuccess,
    required double discount,
    List<TransactionItem>? preloadedLineItemsForCollectPayment,

    /// When true, [collectPayment] updates shift totals and in-memory fields only;
    /// the caller must persist the transaction (e.g. [markTransactionAsCompleted]).
    bool skipTransactionPersist = false,

    /// When true, tax/receipt handling does not call [updateTransaction] for receipt
    /// metadata; the completion persist should include those fields (Capella sale flow).
    bool deferPersistTaxReceiptFields = false,

    /// When true, receipt PDF is generated and uploaded but not opened/printed;
    /// SMS is sent after upload when [DigitalReceiptService.queueSmsAfterReceiptUpload] was called.
    bool sendDigitalReceipt = false,

    /// When set (e.g. POS checkout), skips [resolveCustomerForReceipt] DB lookup.
    Customer? customer,

    /// The CREDIT slice of [amount] — money the customer still owes. It parks
    /// the sale as a loan and never counts as payment received.
    double creditTenderAmount = 0.0,
  }) async {
    try {
      final businessId = ProxyService.box.getBusinessId();
      final branchId = ProxyService.box.getBranchId();
      if (businessId == null || branchId == null) {
        throw Exception('Business ID or Branch ID not found');
      }
      final preambleSw = Stopwatch()..start();
      final taxEnabled = await ProxyService.getStrategy(
        Strategy.capella,
      ).isTaxEnabled(businessId: businessId, branchId: branchId);
      RwApiResponse? response;
      final ebm = await ProxyService.getStrategy(
        Strategy.capella,
      ).ebm(branchId: branchId, fetchRemote: false);
      final hasUser = (await ProxyService.box.bhfId()) != null;
      final isTaxServiceStoped = ProxyService.box.stopTaxService() ?? false;
      logSaleCompletionStage(
        'finalize_preamble',
        preambleSw.elapsedMilliseconds,
        extra: 'tax_enabled=$taxEnabled has_ebm=${ebm != null}',
      );

      // A sale is receipted once, when it first leaves the till: the goods go
      // out and stock is deducted then, whether the customer paid in full,
      // underpaid, or took the lot on CREDIT. Both of those last two park the
      // ticket as a loan, and both still get the receipt for the FULL sale.
      // Only a later installment on an already-parked loan skips it — that sale
      // was receipted when it happened (reprint it from the transaction list).
      final isLoan = transaction.isLoan == true;
      final receiptDecision = decideSalePaymentReceipt(
        transactionAlreadyLoan: isLoan,
        priorNonCreditPaid: transaction.cashReceived ?? 0,
        tenderAmount: amount,
        creditTenderAmount: creditTenderAmount,
        saleTotal: transaction.subTotal ?? 0,
      );
      final isFullyPaid = receiptDecision.isFullyPaid;
      final parksAsLoan = receiptDecision.parksAsLoan;
      final issueReceiptNow = receiptDecision.issueReceiptNow;

      // Ticket Review + Handover workflow (opt-in per business): when enabled, a
      // fully-paid sale is only FLAGGED paid at Pay — payment is recorded and the
      // caller's onComplete persists status `pendingReview`. Tax signing, RRA
      // receipt, fiscal counters and stock deduction are ALL deferred to the
      // Stock Manager's handover step (see [finalizeSaleForHandover] + the
      // handover action). A sale that parks as a loan — underpaid, or any part
      // of it on CREDIT — is never deferred: it is signed, receipted and its
      // stock deducted right here, at the till. When the setting is OFF this
      // branch is skipped entirely.
      final ticketReviewWorkflowEnabled =
          ProxyService.settings.enableTicketReviewWorkflow;
      final deferForReview =
          ticketReviewWorkflowEnabled && !isLoan && !parksAsLoan;
      talker.debug(
        '[ticket_review_workflow] finalizePayment: '
        'ticketReviewWorkflowEnabled=$ticketReviewWorkflowEnabled '
        'isLoan=$isLoan isFullyPaid=$isFullyPaid parksAsLoan=$parksAsLoan '
        'deferForReview=$deferForReview '
        'transactionId=${transaction.id}',
      );
      if (deferForReview) {
        SaleCompletionTrace.current?.note('branch=defer_for_review');
        if (skipTransactionPersist) {
          // Record payment fields in memory; onComplete persists the balances.
          applySalePaymentFieldsInMemory(
            transaction: transaction,
            tenderAmount: amount,
            paymentType: ProxyService.box.paymentType() ?? paymentType,
            customerName: customerNameController.text,
            countryCode: countryCodeController.text,
            preloadedLineItems: preloadedLineItemsForCollectPayment,
            mutateCashFields: false,
          );
          final items =
              preloadedLineItemsForCollectPayment ?? const <TransactionItem>[];
          final saleTotal = items.isEmpty
              ? amount
              : SaleLinePricing.cartNetSubtotal([
                  for (final item in items)
                    (
                      unitPrice: item.price.toDouble(),
                      qty: item.qty.toDouble(),
                      dcAmt: item.dcAmt?.toDouble(),
                      dcRt: item.dcRt?.toDouble(),
                    ),
                ]);
          final derived = deriveSaleCompletionState(
            transactionCashReceived: transaction.cashReceived ?? 0,
            finalSubTotal: saleTotal,
            paymentMethods: [
              PaymentLineForSaleCompletion(amount: amount, method: paymentType),
            ],
          );
          // Shift totals + personal-goal sweep (money IS collected now). This
          // does NOT sign tax or print a receipt.
          scheduleDeferredSaleCollectSideEffects(
            transaction: transaction,
            branchId: branchId,
            bhfId: (await ProxyService.box.bhfId()) ?? '',
            items: items,
            completionStatus: derived.status,
            isProformaMode: ProxyService.box.isProformaMode(),
            isTrainingMode: ProxyService.box.isTrainingMode(),
          );
          ProxyService.box.remove(key: 'pendingCustomerName');
          ProxyService.box.remove(key: 'pendingCustomerTin');
        } else {
          await _completeTransactionAfterTaxValidation(
            transaction,
            customerName: customerNameController.text,
            countryCode: countryCodeController.text,
            preloadedLineItems: preloadedLineItemsForCollectPayment,
            tenderAmount: amount,
            skipTransactionPersist: skipTransactionPersist,
          );
        }
        final reviewCompleteSw = Stopwatch()..start();
        await _awaitPossibleFuture(onComplete());
        logSaleCompletionStage(
          'on_complete',
          reviewCompleteSw.elapsedMilliseconds,
        );
        return RwApiResponse(
          resultCd: "001",
          resultMsg: "Payment recorded — pending review",
        );
      }

      // Sign and print for every first completion, including one that parks as
      // a loan — the supply happened now, so it is fiscalised now. Additional
      // payments on a resumed loan re-sign nothing.
      if (taxEnabled &&
          ebm?.taxServerUrl != null &&
          hasUser &&
          !isTaxServiceStoped &&
          issueReceiptNow) {
        ProxyService.box.writeString(
          key: "getServerUrl",
          value: ebm!.taxServerUrl!,
        );
        ProxyService.box.writeString(key: "bhfId", value: ebm.bhfId);

        // Quick-selling: RRA sign → persist sale → UI success, then PDF/print.
        if (deferPersistTaxReceiptFields) {
          SaleCompletionTrace.current?.note('branch=quick_sell_sign');
          final completionSw = Stopwatch()..start();
          final signSw = Stopwatch()..start();
          final signOutcome = await handleReceiptGeneration(
            formKey: formKey,
            context: context,
            transaction: transaction,
            purchaseCode: purchaseCode,
            onSuccess: onSuccess,
            persistReceiptTransactionFields: false,
            sendDigitalReceipt: sendDigitalReceipt,
            signOnly: true,
            transactionItems: preloadedLineItemsForCollectPayment,
            customer: customer,
          );
          logSaleCompletionStage('rra_sign', signSw.elapsedMilliseconds);
          response = signOutcome.response;
          if (response.resultCd != "000") {
            throw Exception(response.resultMsg);
          }
          final collectSw = Stopwatch()..start();
          if (skipTransactionPersist) {
            // Do not accumulate cashReceived here — markTransactionAsCompleted
            // (onComplete) owns the authoritative loan/complete balances.
            applySalePaymentFieldsInMemory(
              transaction: transaction,
              tenderAmount: amount,
              paymentType: ProxyService.box.paymentType() ?? paymentType,
              customerName: customerNameController.text,
              countryCode: countryCodeController.text,
              preloadedLineItems: preloadedLineItemsForCollectPayment,
              mutateCashFields: false,
            );
            final items = preloadedLineItemsForCollectPayment ?? const [];
            final saleTotal = items.isEmpty
                ? amount
                : SaleLinePricing.cartNetSubtotal([
                    for (final item in items)
                      (
                        unitPrice: item.price.toDouble(),
                        qty: item.qty.toDouble(),
                        dcAmt: item.dcAmt?.toDouble(),
                        dcRt: item.dcRt?.toDouble(),
                      ),
                  ]);
            // Prior paid is still on the row (loan cashReceived); amount is this
            // installment. Passing cashReceived+amount without prior made the
            // "yield to lower payment rows" branch drop the prior and park.
            final priorPaid = transaction.isLoan == true
                ? (transaction.cashReceived ?? 0.0)
                : 0.0;
            final derived = deriveSaleCompletionState(
              transactionCashReceived: transaction.cashReceived ?? 0,
              finalSubTotal: saleTotal,
              paymentMethods: [
                PaymentLineForSaleCompletion(
                  amount: amount,
                  method: paymentType,
                ),
              ],
              priorAlreadyPaidNonCredit: priorPaid,
            );
            scheduleDeferredSaleCollectSideEffects(
              transaction: transaction,
              branchId: branchId,
              bhfId: ebm.bhfId,
              items: items,
              completionStatus: derived.status,
              isProformaMode: ProxyService.box.isProformaMode(),
              isTrainingMode: ProxyService.box.isTrainingMode(),
            );
            ProxyService.box.remove(key: 'pendingCustomerName');
            ProxyService.box.remove(key: 'pendingCustomerTin');
          } else {
            await _completeTransactionAfterTaxValidation(
              transaction,
              customerName: customerNameController.text,
              countryCode: countryCodeController.text,
              preloadedLineItems: preloadedLineItemsForCollectPayment,
              tenderAmount: amount,
              skipTransactionPersist: skipTransactionPersist,
            );
          }
          logSaleCompletionStage(
            'collect_payment',
            collectSw.elapsedMilliseconds,
          );
          final onCompleteSw = Stopwatch()..start();
          await _awaitPossibleFuture(onComplete());
          logSaleCompletionStage(
            'on_complete',
            onCompleteSw.elapsedMilliseconds,
          );

          // Print before heavy Ditto writes (createReceipt/updateCounters) so PDF
          // generation is not stuck behind a congested store queue.
          final printSw = Stopwatch()..start();
          try {
            await _presentReceiptAfterSale(
              formKey: formKey,
              context: context,
              transaction: transaction,
              signedResponse: response,
              purchaseCode: purchaseCode,
              sendDigitalReceipt: sendDigitalReceipt,
              transactionItems: preloadedLineItemsForCollectPayment,
              presentationReceipt: signOutcome.presentationReceipt,
            );
          } catch (e, s) {
            talker.error('Receipt print after sale failed: $e', s);
          }
          logSaleCompletionStage(
            'present_receipt',
            printSw.elapsedMilliseconds,
          );

          scheduleDeferredSaleReceiptPersist(signOutcome.deferredPersist);
          logSaleCompletionStage(
            'finalize_payment_quick_sell',
            completionSw.elapsedMilliseconds,
          );
          return response;
        }

        SaleCompletionTrace.current?.note('branch=tax_receipt');
        final receiptSw = Stopwatch()..start();
        final receiptOutcome = await handleReceiptGeneration(
          formKey: formKey,
          context: context,
          transaction: transaction,
          purchaseCode: purchaseCode,
          onSuccess: onSuccess,
          persistReceiptTransactionFields: !deferPersistTaxReceiptFields,
          sendDigitalReceipt: sendDigitalReceipt,
          transactionItems: preloadedLineItemsForCollectPayment,
          customer: customer,
        );
        logSaleCompletionStage(
          'receipt_generation',
          receiptSw.elapsedMilliseconds,
        );
        response = receiptOutcome.response;
        if (response.resultCd != "000") {
          throw Exception(response.resultMsg);
        } else {
          final afterTaxSw = Stopwatch()..start();
          await _completeTransactionAfterTaxValidation(
            transaction,
            customerName: customerNameController.text,
            countryCode: countryCodeController.text,
            preloadedLineItems: preloadedLineItemsForCollectPayment,
            tenderAmount: amount,
            skipTransactionPersist: skipTransactionPersist,
          );
          logSaleCompletionStage(
            'complete_after_tax_validation',
            afterTaxSw.elapsedMilliseconds,
          );
        }
      } else {
        SaleCompletionTrace.current?.note('branch=no_tax_receipt');
        // For non-tax enabled scenarios OR partial loan payments, complete the transaction data update
        // but it won't be marked as COMPLETE in the DB yet if it's a partial loan payment
        // because collectPayment (called inside) only updates cashReceived and balance.
        final noTaxSw = Stopwatch()..start();
        await _completeTransactionAfterTaxValidation(
          transaction,
          customerName: customerNameController.text,
          countryCode: countryCodeController.text,
          preloadedLineItems: preloadedLineItemsForCollectPayment,
          tenderAmount: amount,
          skipTransactionPersist: skipTransactionPersist,
        );
        logSaleCompletionStage(
          'complete_after_tax_validation',
          noTaxSw.elapsedMilliseconds,
        );

        // Branch is not EBM-registered (or EBM/tax checks above failed for
        // another reason): there's no RRA-signed receipt to print, but the
        // sale still happened, so print a plain, non-fiscal receipt instead.
        // It covers the full sale, so a credit or part-paid ticket gets one
        // too; only later installments on a resumed loan skip it.
        if (issueReceiptNow && !sendDigitalReceipt) {
          // Not awaited: building this PDF and pushing it at a printer took
          // 15.8s of a 28.7s Pay, and it ran *before* onComplete, so the cart
          // stayed on screen and the spinner kept turning until the printer was
          // done. Nothing here decides whether the sale finished — the sale is
          // already recorded, and on this branch there is no RRA signature to
          // wait for either. It prints while the till is free again.
          final plainReceiptSw = Stopwatch()..start();
          unawaited(() async {
            try {
              final items =
                  preloadedLineItemsForCollectPayment ??
                  await ProxyService.getStrategy(
                    Strategy.capella,
                  ).transactionItems(transactionId: transaction.id);
              if (items.isNotEmpty) {
                final bytes = await TaxController(object: transaction)
                    .buildNonFiscalReceiptPdfBytes(
                      transaction: transaction,
                      transactionItems: items,
                      deferPresentation: true,
                    );
                if (bytes != null) {
                  try {
                    formKey.currentState?.reset();
                  } catch (_) {}
                  await printing(
                    bytes,
                    context,
                    transaction: transaction,
                    transactionItems: items,
                  );
                }
              }
            } catch (e, s) {
              talker.error('Non-fiscal receipt print failed: $e', s);
            }
            talker.debug(
              '[sale_completion_timing] non_fiscal_receipt_ms='
              '${plainReceiptSw.elapsedMilliseconds} deferred_after_ui=true',
            );
          }());
        }
      }

      if (response == null) {
        final tailCompleteSw = Stopwatch()..start();
        await _awaitPossibleFuture(onComplete());
        logSaleCompletionStage(
          'on_complete',
          tailCompleteSw.elapsedMilliseconds,
        );
        return RwApiResponse(
          resultCd: "001",
          resultMsg: parksAsLoan ? "Payment recorded" : "Sale completed",
        );
      }

      // Only call onComplete on success, not on error
      final successCompleteSw = Stopwatch()..start();
      await _awaitPossibleFuture(onComplete());
      logSaleCompletionStage(
        'on_complete',
        successCompleteSw.elapsedMilliseconds,
      );

      return response;
    } catch (e) {
      talker.error('Error in finalizePayment: $e');
      rethrow;
    }
  }

  /// Ticket Review + Handover workflow: finalize a paid ticket at the Stock
  /// Manager's handover step — RRA sign + receipt + fiscal counters. Payment was
  /// already recorded at Pay (the ticket is in `awaitingHandover`), so this does
  /// NOT record payment, touch shift totals, or flip status. Throws on RRA
  /// signing failure so the ticket stays awaiting handover.
  ///
  /// Prints nothing itself: the caller completes the ticket first, then calls
  /// `present`, which never throws. It does nothing for a receipt that another
  /// computer signs and prints.
  Future<({RwApiResponse response, Future<void> Function() present})>
  finalizeSaleForHandover({
    required ITransaction transaction,
    required BuildContext context,
    required List<TransactionItem> items,
    String? purchaseCode,
  }) async {
    final businessId = ProxyService.box.getBusinessId();
    final branchId = ProxyService.box.getBranchId();
    if (businessId == null || branchId == null) {
      throw Exception('Business ID or Branch ID not found');
    }
    final taxEnabled = await ProxyService.getStrategy(
      Strategy.capella,
    ).isTaxEnabled(businessId: businessId, branchId: branchId);
    final ebm = await ProxyService.getStrategy(
      Strategy.capella,
    ).ebm(branchId: branchId, fetchRemote: false);
    final hasUser = (await ProxyService.box.bhfId()) != null;
    final isTaxServiceStoped = ProxyService.box.stopTaxService() ?? false;
    final formKey = GlobalKey<FormState>();

    if (taxEnabled &&
        ebm?.taxServerUrl != null &&
        hasUser &&
        !isTaxServiceStoped) {
      ProxyService.box.writeString(
        key: "getServerUrl",
        value: ebm!.taxServerUrl!,
      );
      ProxyService.box.writeString(key: "bhfId", value: ebm.bhfId);

      // Persist invoice/receipt/sarNo to Capella/Ditto even on signOnly so
      // handover retry can skip re-sign and stock IO has a real invoice.
      final signOutcome = await handleReceiptGeneration(
        formKey: formKey,
        context: context,
        transaction: transaction,
        purchaseCode: purchaseCode,
        persistReceiptTransactionFields: true,
        signOnly: true,
        transactionItems: items,
      );
      final response = signOutcome.response;
      if (response.resultCd != "000") {
        throw Exception(response.resultMsg);
      }
      scheduleDeferredSaleReceiptPersist(signOutcome.deferredPersist);
      return (
        response: response,
        // Also without a screen: it then goes to the saved printer.
        present: () => _presentReceiptAfterSale(
          formKey: formKey,
          context: context,
          transaction: transaction,
          signedResponse: response,
          purchaseCode: purchaseCode,
          sendDigitalReceipt: false,
          transactionItems: items,
          presentationReceipt: signOutcome.presentationReceipt,
        ),
      );
    }

    // Branch not EBM-registered: no RRA signature, but still print a plain
    // non-fiscal receipt at handover so the customer gets a document.
    return (
      response: RwApiResponse(resultCd: "001", resultMsg: "Sale completed"),
      present: () async {
        if (items.isEmpty) return;
        try {
          final bytes = await nonFiscalReceiptPdf(transaction, items);
          if (bytes == null) return;
          if (!context.mounted) {
            // Staff left Tickets meanwhile. A picker needs a screen, the saved
            // default printer does not.
            final printed = await _printOnSavedDefaultPrinter(bytes);
            talker.warning(
              'Handover receipt of ${transaction.id} without a screen: '
              'printed=$printed',
            );
            return;
          }
          await printing(
            bytes,
            context,
            transaction: transaction,
            transactionItems: items,
          );
        } catch (e, s) {
          talker.error('Non-fiscal handover receipt print failed: $e', s);
        }
      },
    );
  }

  Future<void> printing(
    Uint8List? bytes,
    BuildContext context, {
    ITransaction? transaction,
    List<TransactionItem>? transactionItems,

    /// When true, always show the branded picker even if a default printer
    /// is saved or only one printer is available.
    bool alwaysShowPicker = false,

    /// Defaults to `<customer>-<yyyyMMdd_HHmmss>.pdf` derived from the sale, so
    /// saved receipts don't all collide on a single `receipt.pdf`.
    String? pdfFilename,

    /// When a printer chosen automatically (saved default or auto-picked)
    /// refuses the job, show the picker instead of giving up. For prints
    /// that are not a completed sale (ticket bills, bar tabs).
    bool pickerIfAutoFails = false,

    /// Replaces the sale wording ("Sale completed… reprint it from
    /// Tickets") when no copy reached the printer named in the argument.
    String Function(String printerName)? notSentMessage,
  }) async {
    final resolvedPdfFilename = pdfFilename ?? receiptPdfFilename(transaction);
    // A browser cannot list printers, so the picker below would only ever
    // offer "Save as PDF". The browser's own print dialog does both.
    if (kIsWeb) {
      if (bytes == null) return;
      await Printing.layoutPdf(
        onLayout: (_) async => bytes,
        name: resolvedPdfFilename,
      );
      return;
    }
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      talker.info(
        '[receipt_presentation] no printer UI on iOS/Android — receipt not '
        'printed from this device',
      );
    } else {
      if (!alwaysShowPicker &&
          await _printOnBuiltinPrinter(bytes, probeSerial: false)) {
        return;
      }
      List<Printer> printers;
      try {
        printers = await listPrintersSafely(refresh: alwaysShowPicker);
      } catch (e) {
        talker.warning(
          '[receipt_presentation] listing printers failed or timed out '
          '(${printerListTimeout.inSeconds}s): $e — continuing with none',
        );
        printers = const <Printer>[];
      }
      if (printers.isEmpty) {
        talker.info(
          '[receipt_presentation] the OS reported no printers; the picker will '
          'offer Save as PDF only',
        );
      }

      Printer? selectedPrinter;
      bool saveAsPdf = false;
      int copies = 1;
      // Whether the cashier picked [selectedPrinter] just now, rather than it
      // being the saved default or the auto-picked one.
      var pickedNow = false;

      // Try to find default printer
      final String? savedPrinterName = ProxyService.box.readString(
        key: 'defaultPrinter',
      );
      if (!alwaysShowPicker && savedPrinterName != null) {
        try {
          // Find by name
          selectedPrinter = printers.firstWhere(
            (p) => p.name == savedPrinterName,
          );
          talker.info(
            '[receipt_presentation] printing directly on the saved default '
            'printer "${selectedPrinter.name}" — no picker is shown once a '
            'default exists',
          );
        } catch (e) {
          // Renamed driver or removed printer: forget it so the auto-pick
          // below can adopt whatever is attached now. Not when the list is
          // empty — that is usually enumeration timing out (see above), and
          // the saved printer is still fine.
          talker.warning(
            '[receipt_presentation] saved default printer "$savedPrinterName" '
            'is not among the ${printers.length} listed',
          );
          if (printers.isNotEmpty) {
            ProxyService.box.remove(key: 'defaultPrinter');
          }
        }
      }

      if (!alwaysShowPicker && selectedPrinter == null) {
        // Windows always lists software printers (PDF/XPS writers, OneNote,
        // Fax, AnyDesk) beside the real one, so "exactly one printer" never
        // held on a till. Ignore those and adopt the one real printer (or the
        // OS default among several).
        final auto = pickAutoReceiptPrinter(printers);
        if (auto != null) {
          selectedPrinter = auto;
          talker.info(
            '[receipt_presentation] receipt printer "${auto.name}" picked '
            'automatically from ${printers.length} listed; adopting it as the '
            'default, so no picker will be shown for later sales either',
          );
          ProxyService.box.writeString(key: 'defaultPrinter', value: auto.name);
        }
      }

      // No Windows printer to use: a fresh till without a driver. Look for a
      // built-in one before asking the cashier to pick.
      if (!alwaysShowPicker &&
          selectedPrinter == null &&
          await _printOnBuiltinPrinter(bytes, probeSerial: true)) {
        return;
      }

      if (selectedPrinter == null) {
        // If we have context and it's mounted, ask user
        if (context.mounted) {
          talker.info(
            '[receipt_presentation] no default printer and '
            '${printers.length} attached — showing the picker',
          );
          final result = await showPrinterPickerDialog(
            context: context,
            printers: printers,
            defaultPrinterName: savedPrinterName,
            itemCount: transactionItems?.length ?? 1,
            amount: transaction?.subTotal ?? 0,
            currency: ProxyService.box.defaultCurrency(),
            invoiceNumber: transaction?.invoiceNumber,
          );
          if (result == null) {
            talker.info(
              '[receipt_presentation] picker cancelled — receipt not printed',
            );
            return;
          }
          selectedPrinter = result.printer;
          saveAsPdf = result.saveAsPdf;
          copies = result.copies;
          pickedNow = true;
          // Save as default if a physical printer was selected
          if (selectedPrinter != null) {
            ProxyService.box.writeString(
              key: 'defaultPrinter',
              value: selectedPrinter.name,
            );
          }
        } else {
          talker.warning(
            '[receipt_presentation] cannot pick a printer: no default saved and '
            'the screen is gone — receipt not printed',
          );
          return;
        }
      }

      if (bytes == null) return;

      if (saveAsPdf) {
        if (!kIsWeb && UniversalPlatform.isDesktop) {
          // Opens the copy already saved in Documents, after an "Opening
          // receipt…" snackbar. Returns at once; nothing waits for the viewer.
          await openPdfBytesOnDesktop(
            bytes: bytes,
            filename: resolvedPdfFilename,
            context: context,
          );
        } else {
          await Printing.sharePdf(bytes: bytes, filename: resolvedPdfFilename);
        }
        return;
      }

      if (selectedPrinter != null) {
        talker.info(
          '[receipt_presentation] sending $copies cop'
          '${copies > 1 ? "ies" : "y"} to "${selectedPrinter.name}"',
        );
        var submitted = 0;
        for (var i = 0; i < copies; i++) {
          try {
            // directPrintPdf is FutureOr, so normalise before bounding it.
            await Future<bool>.value(
              Printing.directPrintPdf(
                printer: selectedPrinter,
                onLayout: (PdfPageFormat format) async => bytes,
              ),
            ).timeout(_printerSubmitTimeout);
            submitted++;
          } catch (e) {
            talker.error(
              '[receipt_presentation] the printer did not accept the receipt '
              '(copy ${i + 1} of $copies, timeout '
              '${_printerSubmitTimeout.inSeconds}s): $e',
            );
            break;
          }
        }
        if (submitted == 0) {
          // An auto-chosen Windows queue can point at a dead port while the
          // till's built-in printer sits on a COM port, which was not probed
          // because Windows listed a printer. Try it before the picker.
          if (pickerIfAutoFails &&
              !pickedNow &&
              await _printOnBuiltinPrinter(bytes, probeSerial: true)) {
            return;
          }
          if (pickerIfAutoFails && !pickedNow && context.mounted) {
            talker.info(
              '[receipt_presentation] "${selectedPrinter.name}" refused the '
              'job — showing the picker',
            );
            return printing(
              bytes,
              context,
              transaction: transaction,
              transactionItems: transactionItems,
              alwaysShowPicker: true,
              pdfFilename: pdfFilename,
              notSentMessage: notSentMessage,
            );
          }
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  notSentMessage?.call(selectedPrinter.name) ??
                      'Sale completed. The receipt could not be sent to '
                          '${selectedPrinter.name} — reprint it from Tickets.',
                ),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 5),
              ),
            );
          }
          return;
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Sent ${copies > 1 ? '$copies copies' : '1 copy'} to ${selectedPrinter.name}',
              ),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(milliseconds: 2400),
            ),
          );
        }
      }
    }
  }

  FilterType getFilterType({String? transactionType}) {
    if (transactionType == "NR") {
      return FilterType.NR;
    }
    if (transactionType == "CR") {
      return FilterType.CR;
    }
    if (transactionType == "CS") {
      return FilterType.CS;
    }
    if (transactionType == "TR") {
      return FilterType.TR;
    }
    if (ProxyService.box.isProformaMode()) {
      return FilterType.PS;
    } else if (ProxyService.box.isTrainingMode()) {
      return FilterType.TS;
    } else {
      return FilterType.NS;
    }
  }

  Future<
    ({
      RwApiResponse response,
      DeferredSaleReceiptPersist? deferredPersist,
      Receipt? presentationReceipt,
    })
  >
  handleReceiptGeneration({
    String? purchaseCode,
    ITransaction? transaction,
    required GlobalKey<FormState> formKey,
    void Function()? onSuccess,
    required BuildContext context,
    bool persistReceiptTransactionFields = true,
    bool sendDigitalReceipt = false,
    bool signOnly = false,
    bool presentationOnly = false,
    RwApiResponse? signedResponse,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceiptForPdf,
    Customer? customer,
  }) async {
    try {
      if (sendDigitalReceipt && !presentationOnly) {
        await DigitalReceiptService.queueSmsAfterReceiptUpload(transaction!.id);
      }

      final responseFrom = await TaxController(object: transaction!)
          .handleReceipt(
            purchaseCode: purchaseCode,
            filterType: getFilterType(transactionType: transaction.receiptType),
            onSuccess: onSuccess,
            persistReceiptTransactionFields: persistReceiptTransactionFields,
            skipPresentation: sendDigitalReceipt,
            // Presentation is owned by [printing] below (printer picker).
            deferPresentation: true,
            signOnly: signOnly,
            presentationOnly: presentationOnly,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceiptForPdf,
            customer: customer,
          );
      final (:response, :bytes, :deferredPersist, :presentationReceipt) =
          responseFrom;

      if (!signOnly) {
        try {
          formKey.currentState?.reset();
        } catch (_) {}

        if (bytes != null && !sendDigitalReceipt) {
          // On this path (purchase code / non-deferred) the sale is completed
          // *after* this returns, so presentation must never decide whether a
          // sale finishes. RRA has already signed by now: letting a printer
          // fault throw here rolled the sale back to PENDING while the receipt
          // existed at RRA, and letting it hang froze the till with a full cart
          // and a spinning Pay button.
          try {
            await printing(
              bytes,
              context,
              transaction: transaction,
              transactionItems: transactionItems,
            );
          } catch (e, s) {
            talker.error(
              '[receipt_presentation] printing failed after the receipt was '
              'signed; completing the sale anyway (reprint from Tickets): $e',
              s,
            );
          }
        }
      }
      return (
        response: response,
        deferredPersist: deferredPersist,
        presentationReceipt: presentationReceipt,
      );
    } catch (e) {
      rethrow;
    }
  }

  Future<void> _presentReceiptAfterSale({
    required GlobalKey<FormState> formKey,
    required BuildContext context,
    required ITransaction transaction,
    required RwApiResponse signedResponse,
    String? purchaseCode,
    required bool sendDigitalReceipt,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceipt,
  }) async {
    // It prints on the computer that signs it; there is nothing here to lay out.
    if (signedResponse.delegated) return;
    try {
      final responseFrom = await TaxController(object: transaction)
          .handleReceipt(
            purchaseCode: purchaseCode,
            filterType: getFilterType(transactionType: transaction.receiptType),
            persistReceiptTransactionFields: false,
            skipPresentation: sendDigitalReceipt,
            // Presentation is owned by [printing] below (printer picker).
            deferPresentation: true,
            presentationOnly: true,
            signedResponse: signedResponse,
            transactionItems: transactionItems,
            presentationReceiptForPdf: presentationReceipt,
          );
      final bytes = responseFrom.bytes;

      // Every exit below used to be silent, so a signed EBM sale that printed
      // nothing looked identical to one that printed fine. Say which it was.
      if (bytes == null) {
        talker.warning(
          '[receipt_presentation] skipped: receipt PDF produced no bytes '
          'txn=${transaction.id}',
        );
        return;
      }
      if (sendDigitalReceipt) {
        talker.info(
          '[receipt_presentation] skipped: digital receipt is ON — sending by '
          'SMS instead of printing txn=${transaction.id}',
        );
        return;
      }
      if (!context.mounted) {
        // The checkout screen was torn down while the sale finished. A picker
        // needs a context; a saved default printer does not. Print anyway
        // rather than silently dropping the receipt for a completed sale.
        talker.warning(
          '[receipt_presentation] host context gone before print '
          'txn=${transaction.id} — trying the saved default printer',
        );
        final printed = await _printOnSavedDefaultPrinter(bytes);
        talker.warning(
          '[receipt_presentation] context-free fallback '
          '${printed ? "printed on the default printer" : "found no default printer; receipt not printed"} '
          'txn=${transaction.id}',
        );
        return;
      }
      try {
        formKey.currentState?.reset();
      } catch (_) {}
      await printing(
        bytes,
        context,
        transaction: transaction,
        transactionItems: transactionItems,
      );
    } catch (e, s) {
      talker.error(
        '[receipt_presentation] deferred receipt print failed: $e',
        s,
      );
    }
  }

  /// The plain receipt of a sale without EBM.
  @visibleForTesting
  Future<Uint8List?> nonFiscalReceiptPdf(
    ITransaction transaction,
    List<TransactionItem> items,
  ) => TaxController(object: transaction).buildNonFiscalReceiptPdfBytes(
    transaction: transaction,
    transactionItems: items,
    deferPresentation: true,
  );

  /// Prints [bytes] on the saved default printer, with no [BuildContext].
  ///
  /// Returns false when there is nothing to print to — no default saved, or the
  /// saved one is no longer attached — in which case the caller must say so
  /// rather than treat the receipt as delivered.
  Future<bool> _printOnSavedDefaultPrinter(Uint8List bytes) async {
    // A browser cannot enumerate printers; its print dialog needs no context.
    if (kIsWeb) {
      await Printing.layoutPdf(onLayout: (_) async => bytes);
      return true;
    }
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) return false;
    if (await _printOnBuiltinPrinter(bytes, probeSerial: false)) return true;
    final savedPrinterName = ProxyService.box.readString(key: 'defaultPrinter');
    try {
      final printers = await listPrintersSafely();
      Printer? match;
      for (final printer in printers) {
        if (printer.name == savedPrinterName) {
          match = printer;
          break;
        }
      }
      match ??= pickAutoReceiptPrinter(printers);
      if (match == null)
        return await _printOnBuiltinPrinter(bytes, probeSerial: true);
      await Printing.directPrintPdf(
        printer: match,
        onLayout: (PdfPageFormat format) async => bytes,
      );
      return true;
    } catch (e, s) {
      talker.error(
        '[receipt_presentation] default-printer fallback failed: $e',
        s,
      );
      return false;
    }
  }

  /// Prints the receipt's ESC/POS rendering (see [receiptEscPos]) on the
  /// till's built-in thermal printer, with no Windows driver involved.
  ///
  /// Uses the saved built-in printer, else one that is plugged in and
  /// identifies itself without printing (a USB receipt printer, a printer on
  /// LPT) — preferred over Windows queues, which on tills are often set up
  /// for the wrong paper or point at a dead port. [probeSerial] also walks
  /// the COM ports, which takes seconds: only when Windows has no printer.
  Future<bool> _printOnBuiltinPrinter(
    Uint8List? bytes, {
    required bool probeSerial,
  }) async {
    final escpos = bytes == null ? null : receiptEscPos[bytes];
    if (escpos == null) return false;
    final builtin = BuiltinPrinterService.instance;
    final printed = await builtin.tryPrint(escpos, probeSerial: probeSerial);
    final target = builtin.savedTarget;
    talker.info(
      printed
          ? '[receipt_presentation] printed on the built-in printer '
                '${target?.label}'
          : '[receipt_presentation] no built-in printer printed'
                '${target == null ? '' : ' (saved ${target.label})'}',
    );
    return printed;
  }

  ///  combines the `saveTransaction` and  `ProxyService.strategy.updateTransaction` calls into a single, more streamlined function

  ///Completes the transaction
  Future<void> completeTransaction({
    required ITransaction pendingTransaction,
    String? sarTyCd,
  }) async {
    await _completeTransaction(
      pendingTransaction: pendingTransaction,
      sarTyCd: sarTyCd,
    );
  }

  Future<void> _completeTransaction({
    required ITransaction pendingTransaction,
    String? sarTyCd,
  }) async {
    final businessId = ProxyService.box.getBusinessId();
    final branchId = ProxyService.box.getBranchId();
    if (businessId == null || branchId == null) {
      throw Exception('Business ID or Branch ID not found');
    }

    Business? business = await ProxyService.getStrategy(
      Strategy.capella,
    ).getBusiness(businessId: businessId);

    final bool isEbmEnabled = await ProxyService.getStrategy(
      Strategy.capella,
    ).isTaxEnabled(businessId: business!.id, branchId: branchId);
    if (isEbmEnabled) {
      try {
        await ProxyService.getStrategy(Strategy.capella).updateTransaction(
          sarTyCd: sarTyCd,
          isUnclassfied: true,
          transaction: pendingTransaction,
          status: COMPLETE,
          ebmSynced: false,
        );
      } catch (e) {
        talker.error('Error completing transaction: $e');
        rethrow;
      }
    }
  }

  /// Completes the transaction after tax validation has succeeded
  /// This ensures we only mark the transaction as complete after we've received
  /// a successful response from the tax service
  Future<void> _completeTransactionAfterTaxValidation(
    ITransaction transaction, {
    required String customerName,
    required String countryCode,
    List<TransactionItem>? preloadedLineItems,
    required double tenderAmount,
    bool skipTransactionPersist = false,
  }) async {
    try {
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) {
        throw Exception('Branch ID not found');
      }

      final bhfId = (await ProxyService.box.bhfId()) ?? "00";
      const eps = 0.0001;
      var amount = tenderAmount;
      if (amount <= eps) {
        amount =
            double.tryParse(
              ProxyService.box.readString(key: 'receivedAmount') ?? "0",
            ) ??
            0;
      }
      if (amount <= eps) {
        amount = ProxyService.box.getCashReceived() ?? 0;
      }
      final discount =
          double.tryParse(
            ProxyService.box.readString(key: 'discountRate') ?? "0",
          ) ??
          0;
      final paymentType = ProxyService.box.paymentType() ?? "CASH";
      // Domain type for Capella business logic (e.g. personal-goal sweep) must be
      // [TransactionType.sale], not [transaction.receiptType] (EBM filter codes
      // like NS/PS from [getFilterType]).
      final transactionTypeForCollect =
          transaction.transactionType ?? TransactionType.sale;
      Customer? customer;
      if (transaction.customerId != null &&
          transaction.customerId!.isNotEmpty &&
          transaction.customerTin != null &&
          transaction.customerTin!.isNotEmpty) {
        customer = (await ProxyService.getStrategy(
          Strategy.capella,
        ).customers(id: transaction.customerId)).firstOrNull;
      }

      // Prefer non-empty session/typed name, then attached customer, then the
      // denormalized ticket fields (till finalize) / controller argument.
      String? nonEmpty(String? v) {
        final t = v?.trim();
        return (t == null || t.isEmpty) ? null : t;
      }

      final finalCustomerName =
          nonEmpty(ProxyService.box.customerName()) ??
          nonEmpty(customer?.custNm) ??
          nonEmpty(customerName) ??
          nonEmpty(transaction.customerName);
      // Calculate and update tax amount before finalizing payment
      final items =
          preloadedLineItems ??
          await ProxyService.getStrategy(
            Strategy.capella,
          ).transactionItems(transactionId: transaction.id);
      double totalTax = 0.0;
      for (final item in items) {
        totalTax += item.taxAmt?.toDouble() ?? 0.0;
      }

      // Update transaction with calculated tax amount
      transaction.taxAmount = totalTax;

      // [collectPayment] runs before [onComplete] (e.g. PreviewCart's
      // [markTransactionAsCompleted]), so [transaction.status] is often still
      // pending here. Derive the same completion vs parked outcome as the cart
      // so personal-goal auto-sweep sees `completed` when appropriate.
      final saleTotalForDerived = items.isEmpty
          ? amount
          : items.fold<double>(
              0,
              (a, b) => a + (b.price.toDouble() * b.qty.toDouble()),
            );
      // For resumed loans, cashReceived is prior paid; [amount] is this
      // installment. Do not pre-sum them into transactionCashReceived — that
      // tripped "yield to lower payment rows" and parked a fully-paid ticket.
      final priorPaidForDerived = transaction.isLoan == true
          ? (transaction.cashReceived ?? 0.0)
          : 0.0;
      final derivedCompletion = deriveSaleCompletionState(
        transactionCashReceived: transaction.cashReceived ?? 0,
        finalSubTotal: saleTotalForDerived,
        paymentMethods: [
          PaymentLineForSaleCompletion(amount: amount, method: paymentType),
        ],
        priorAlreadyPaidNonCredit: priorPaidForDerived,
      );

      // Ticket Review + Handover workflow (opt-in per business): a fully-paid
      // ticket is persisted as PENDING_REVIEW instead of COMPLETE so it stays
      // visible in the Review Queue. Payment/tax timing is unchanged — only
      // the persisted status is redirected; `derivedCompletion.status` below
      // still carries the real outcome for financial-sweep eligibility.
      final persistedCompletionStatus = applyTicketReviewWorkflowRedirect(
        derivedStatus: derivedCompletion.status,
        ticketReviewWorkflowEnabled:
            ProxyService.settings.enableTicketReviewWorkflow,
      );

      // NOTE: do NOT mutate transaction.isLoan here. Setting it before
      // collectPayment forces its loan branch, which changes cashReceived /
      // lastPaymentDate handling and breaks the parked-as-loan completion
      // derived later by markTransactionAsCompleted. The parked status alone
      // signals the loan; the journal poster and customer linker derive
      // loan-ness from completionStatus (see PosJournalPoster / LoanCustomerLinker).

      // Collect payment via Capella so items are read from Ditto.
      // When the caller will persist via markTransactionAsCompleted, skip both
      // the Ditto write and in-memory cash accumulation so stale
      // remainingBalance=0 cannot leak into a later partial update.
      await ProxyService.getStrategy(Strategy.capella).collectPayment(
        branchId: branchId,
        isProformaMode: ProxyService.box.isProformaMode(),
        isTrainingMode: ProxyService.box.isTrainingMode(),
        countryCode: countryCode,
        bhfId: bhfId,
        customerName: finalCustomerName,
        // A failed customer lookup must not wipe the TIN Pay already put on
        // the sale: the receipt prints transaction.customerTin.
        customerTin: keepSaleCustomerTin(
          passedTin: customer?.custTin,
          saleTin: transaction.customerTin,
        ),
        cashReceived: amount,
        transaction: transaction,
        categoryId: transaction.categoryId,
        transactionType: transactionTypeForCollect,
        isIncome: true,
        paymentType: paymentType,
        discount: discount,
        directlyHandleReceipt: false,
        customerPhone:
            nonEmpty(customer?.telNo) ??
            nonEmpty(ProxyService.box.currentSaleCustomerPhoneNumber()) ??
            nonEmpty(transaction.customerPhone),
        preloadedLineItems: items,
        skipTransactionPersist: skipTransactionPersist,
        skipCashMutation: skipTransactionPersist,
        completionStatus: persistedCompletionStatus,
        financialCompletionStatus: derivedCompletion.status,
      );
      // Clean up temporary storage
      ProxyService.box.remove(key: 'pendingCustomerName');
      ProxyService.box.remove(key: 'pendingCustomerTin');

      talker.debug(
        'Transaction ${transaction.id} completed successfully after tax validation',
      );
    } catch (e) {
      talker.error('Error in _completeTransactionAfterTaxValidation: $e');
      rethrow;
    }
  }
}
