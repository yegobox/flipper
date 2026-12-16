import 'package:flipper_dashboard/services/sale_exchange_service.dart';
import 'package:flipper_dashboard/services/transaction_refund_helpers.dart';
import 'package:flipper_dashboard/utils/ebm_receipt_gate.dart';
import 'package:flipper_dashboard/utils/sale_stock_deduction.dart';
import 'package:flipper_dashboard/widgets/purchase_code_dialog.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/domain/party/party_validation.dart';
import 'package:flipper_models/sync/shift_sync.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:talker_flutter/talker_flutter.dart';

class TransactionRefundRequest {
  const TransactionRefundRequest({
    required this.transaction,
    required this.refundAmount,
    required this.reason,
    required this.method,
    this.purchaseCode,
  });

  final ITransaction transaction;
  final double refundAmount;
  final String reason;
  final String method;
  final String? purchaseCode;
}

class TransactionRefundResult {
  const TransactionRefundResult({
    required this.transaction,
    required this.refundAmount,
    required this.partial,
    this.printed = true,
  });

  final ITransaction transaction;
  final double refundAmount;
  final bool partial;

  /// False when RRA signed the refund but its receipt did not print: the
  /// refund is done, and its receipt is reprinted from Transaction Reports.
  final bool printed;
}

class TransactionRefundException implements Exception {
  TransactionRefundException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Shared refund execution for income detail and legacy [Refund] dialog.
class TransactionRefundService {
  TransactionRefundService({
    Talker? talker,
    SaleExchangeService? exchange,
    Future<bool> Function()? purchaseCodeRequired,
    Future<bool> Function()? ebmWillSign,
    Future<void> Function(ITransaction transaction, FilterType filterType)?
    signReceipt,
  }) : _talker = talker ?? TalkerFlutter.init(),
       _exchange = exchange,
       _signAndPrint = signReceipt ?? _taxControllerSignAndPrint,
       _purchaseCodeRequired =
           purchaseCodeRequired ?? branchRequiresPurchaseCode,
       _ebmWillSign = ebmWillSign ?? ebmWillSignReceipt;

  final Talker _talker;
  final SaleExchangeService? _exchange;

  /// Signs a receipt with RRA and prints it (TaxController.handleReceipt).
  final Future<void> Function(ITransaction transaction, FilterType filterType)
  _signAndPrint;

  static Future<void> _taxControllerSignAndPrint(
    ITransaction transaction,
    FilterType filterType,
  ) async {
    await TaxController(object: transaction)
        .handleReceipt(filterType: filterType);
  }

  /// Server-owned `ebms.purchase_code_required`: off means a TIN refund is
  /// signed without asking for the buyer's purchase code.
  final Future<bool> Function() _purchaseCodeRequired;

  /// Whether EBM will sign a receipt on this branch at all, as Pay and the
  /// exchange check before asking for the code.
  final Future<bool> Function() _ebmWillSign;

  /// Whether refunding or copying [transaction] needs the buyer's purchase
  /// code. It follows how the sale was signed
  /// ([ITransaction.purchaseCodeSkipped]); a sale signed before that was
  /// recorded follows the branch's current setting. Like Pay, it never asks
  /// when EBM won't sign the refund.
  ///
  /// [ebmWillSign] is the signing state the caller already settled: the RRA
  /// refund path passes true, so a failed signing lookup can't skip the code
  /// on a refund that RRA signs anyway. Left out, it is looked up.
  Future<bool> needsPurchaseCodeFor(
    ITransaction transaction, {
    bool? ebmWillSign,
  }) async {
    // A phone saved as the TIN (older customers) is no TIN.
    final tin = rraBuyerTin(
      transaction.customerTin,
      phone: transaction.customerPhone,
    );
    if (tin == null) return false;
    // A training refund is not fiscal: RWTax signs it without the buyer's
    // TIN or code, so a training sale never asks (older ones included).
    if (transaction.receiptType?.trim().toUpperCase() == 'TS') return false;
    if (!(ebmWillSign ?? await _ebmWillSign())) return false;
    final skipped = transaction.purchaseCodeSkipped;
    if (skipped != null) return !skipped;
    return _purchaseCodeRequired();
  }

  static Future<bool> showPurchaseCodeDialog(BuildContext context) async {
    final code = await PurchaseCodeDialog.show(context);
    if (code == null) return false;
    ProxyService.box.writeString(key: 'purchaseCode', value: code);
    return true;
  }

  void validateCanRefund(ITransaction transaction) {
    final reason = refundBlockReason(transaction);
    if (reason != null) {
      throw TransactionRefundException(reason);
    }
  }

  /// A sale with item exchanges cannot also be refunded: the exchanged items
  /// were already credited. If the lookup itself fails the refund is blocked
  /// too: a signed refund cannot be undone, so "unknown" must not credit the
  /// customer twice.
  Future<void> rejectIfExchanged(ITransaction transaction) async {
    bool exchanged;
    try {
      exchanged = await (_exchange ?? SaleExchangeService(talker: _talker))
          .hasExchanges(transaction);
    } catch (e) {
      _talker.warning('Exchange lookup before refund failed: $e');
      throw TransactionRefundException(
        FlipperL10n.current.refundExchangeCheckFailed,
      );
    }
    if (exchanged) {
      throw TransactionRefundException(
        FlipperL10n.current.refundBlockedAfterExchange,
      );
    }
  }

  /// Whether the refund must go to RRA, from [readEbmOn]. If the EBM status
  /// cannot be read the refund is blocked: treating "unknown" as off would
  /// complete it locally with no RRA refund receipt.
  Future<bool> requireEbmStatus(Future<bool> Function() readEbmOn) async {
    try {
      return await readEbmOn();
    } catch (e) {
      _talker.warning('EBM status lookup before refund failed: $e');
      throw TransactionRefundException(
        FlipperL10n.current.refundEbmCheckFailed,
      );
    }
  }

  Future<void> restoreStock({
    required String transactionId,
    required double refundAmount,
    required double originalTotal,
  }) async {
    final capella = ProxyService.getStrategy(Strategy.capella);
    final items = await capella.transactionItems(transactionId: transactionId);
    if (items.isEmpty) {
      throw TransactionRefundException(FlipperL10n.current.refundNoLineItems);
    }

    // Resolve stock-tracked lines first, then allocate restore qtys as a set so
    // a small partial refund does not restore ≥1 unit on every qty-1 line.
    final stockLines = <({TransactionItem item, String stockId})>[];
    // A combo line returns its components' stock (see saleLinesForStock).
    for (final item in await saleLinesForStock(items, capella)) {
      final variant = await capella.getVariant(id: item.variantId);
      if (variant == null || variant.itemTyCd == '3') continue;
      final stockId = variant.stockId;
      if (stockId == null || stockId.isEmpty) continue;
      stockLines.add((item: item, stockId: stockId));
    }
    if (stockLines.isEmpty) return;

    final restoreQtys = stockRestoreAmountsForLines(
      lineQtys: [for (final line in stockLines) line.item.qty],
      lineIds: [for (final line in stockLines) line.item.id],
      refundAmount: refundAmount,
      originalTotal: originalTotal,
    );

    for (var i = 0; i < stockLines.length; i++) {
      final qty = restoreQtys[i];
      if (qty <= 0) continue;

      await ProxyService.strategy.updateStock(
        stockId: stockLines[i].stockId,
        currentStock: qty,
        appending: true,
      );
    }
  }

  Future<ITransaction> persistRefundMetadata({
    required ITransaction transaction,
    required double refundAmount,
    required String reason,
    required String method,
  }) async {
    final originalTotal = transaction.subTotal ?? 0;
    final status = refundStatusForAmount(refundAmount, originalTotal);

    await ProxyService.getStrategy(Strategy.capella).updateTransaction(
      transaction: transaction,
      isRefunded: true,
      status: status,
      refundedAmount: refundAmount,
      refundReason: reason,
      refundMethod: method,
      updatedAt: DateTime.now().toUtc(),
      lastTouched: DateTime.now().toUtc(),
    );

    try {
      await shiftSync.updateShiftTotals(
        transactionAmount: refundAmount,
        isRefund: true,
      );
    } catch (e) {
      _talker.warning('updateShiftTotals skipped or failed: $e');
    }

    return transaction.copyWith(
      isRefunded: true,
      status: status,
      refundedAmount: refundAmount,
      refundReason: reason,
      refundMethod: method,
    );
  }

  Future<TransactionRefundResult> execute({
    required TransactionRefundRequest request,

    /// The branch fiscalises through EBM, so the refund goes to RRA as a
    /// refund receipt. Not the same as VAT-registered.
    required bool ebmOn,
    BuildContext? context,
    Future<bool> Function()? requestPurchaseCode,
  }) async {
    final transaction = request.transaction;
    validateCanRefund(transaction);
    await rejectIfExchanged(transaction);

    final originalTotal = transaction.subTotal ?? 0;
    if (request.refundAmount <= 0) {
      throw TransactionRefundException(
        FlipperL10n.current.refundAmountMustBePositive,
      );
    }
    if (request.refundAmount > originalTotal + 0.001) {
      throw TransactionRefundException(
        FlipperL10n.current.refundAmountExceedsOriginal,
      );
    }

    if (ebmOn) {
      if (isPartialRefund(request.refundAmount, originalTotal)) {
        throw TransactionRefundException(
          FlipperL10n.current.refundPartialVatUnsupported,
        );
      }
      return _executeVatRefund(
        request: request,
        requestPurchaseCode: requestPurchaseCode,
        context: context,
      );
    }

    if (refundRestoresStock(transaction)) {
      await restoreStock(
        transactionId: transaction.id,
        refundAmount: request.refundAmount,
        originalTotal: originalTotal,
      );
    }

    final updated = await persistRefundMetadata(
      transaction: transaction,
      refundAmount: request.refundAmount,
      reason: request.reason,
      method: request.method,
    );

    return TransactionRefundResult(
      transaction: updated,
      refundAmount: request.refundAmount,
      partial: isPartialRefund(request.refundAmount, originalTotal),
    );
  }

  Future<TransactionRefundResult> _executeVatRefund({
    required TransactionRefundRequest request,
    Future<bool> Function()? requestPurchaseCode,
    BuildContext? context,
  }) async {
    final transaction = request.transaction;
    // [execute] only comes here with EBM on (read by [requireEbmStatus],
    // which blocks when unknown): this refund is signed.
    if (await needsPurchaseCodeFor(transaction, ebmWillSign: true)) {
      final gotCode = requestPurchaseCode != null
          ? await requestPurchaseCode()
          : (context != null ? await showPurchaseCodeDialog(context) : false);
      if (!gotCode) {
        throw TransactionRefundException(
          FlipperL10n.current.refundPurchaseCodeRequired,
        );
      }
    }

    final receiptType = resolveVatRefundReceiptType(transaction);
    if (receiptType == null) {
      throw TransactionRefundException(
        FlipperL10n.current.refundCannotRefundReceiptType,
      );
    }

    final originalTotal = transaction.subTotal ?? 0;
    final refundAmount = request.refundAmount;

    if (receiptType == 'NR') {
      await restoreStock(
        transactionId: transaction.id,
        refundAmount: refundAmount,
        originalTotal: originalTotal,
      );
    }

    final filterType = _filterTypeFromReceiptType(receiptType);
    final printed = await _signReceipt(transaction, filterType);

    // Recorded even when the receipt did not print: RRA has the refund, and
    // a sale left refundable was refunded at RRA a second time.
    final updated = await persistRefundMetadata(
      transaction: transaction,
      refundAmount: refundAmount,
      reason: request.reason,
      method: request.method,
    );

    _talker.info('VAT refund completed for transaction ${transaction.id}');

    return TransactionRefundResult(
      transaction: updated,
      refundAmount: refundAmount,
      partial: false,
      printed: printed,
    );
  }

  FilterType _filterTypeFromReceiptType(String receiptType) {
    switch (receiptType) {
      case 'NR':
        return FilterType.NR;
      case 'CR':
        return FilterType.CR;
      case 'TR':
        return FilterType.TR;
      default:
        return FilterType.NR;
    }
  }

  /// Signs [filterType] for [transaction] with RRA and prints it. Returns
  /// false when RRA signed it but it did not print, which is not a failure
  /// (see [ReceiptSignedNotPrintedException]): signing again would make a
  /// second receipt at RRA.
  Future<bool> _signReceipt(
    ITransaction transaction,
    FilterType filterType,
  ) async {
    try {
      await _signAndPrint(transaction, filterType);
      return true;
    } on ReceiptSignedNotPrintedException catch (e) {
      _talker.warning(e.toString());
      return false;
    }
  }

  /// Legacy full-refund path used by desktop [Refund] widget (always full
  /// amount). Returns false when the refund receipt was signed but did not
  /// print.
  Future<bool> executeLegacyFullRefund({
    required ITransaction transaction,
    required double refundAmount,
    required String receiptType,
  }) async {
    validateCanRefund(transaction);
    await rejectIfExchanged(transaction);
    final originalTotal = transaction.subTotal ?? 0;

    if (receiptType == 'NR') {
      await restoreStock(
        transactionId: transaction.id,
        refundAmount: refundAmount,
        originalTotal: originalTotal,
      );
    }

    final filterType = _filterTypeFromReceiptType(receiptType);
    final printed = await _signReceipt(transaction, filterType);
    if (filterType == FilterType.CR ||
        filterType == FilterType.NR ||
        filterType == FilterType.TR) {
      // Recorded even when the receipt did not print (see _executeVatRefund).
      await persistRefundMetadata(
        transaction: transaction,
        refundAmount: refundAmount,
        reason: ProxyService.box.readString(key: 'getRefundReason') ?? '05',
        method: transaction.paymentType ?? 'cash',
      );
    }
    return printed;
  }

  /// Signs and prints a receipt copy. Returns false when RRA signed the copy
  /// but it did not print: the cashier reprints it, never signs another.
  Future<bool> handleReceiptCopy({
    required ITransaction transaction,
    required FilterType filterType,
  }) => _signReceipt(transaction, filterType);
}
