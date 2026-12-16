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
    this.notPrinted,
  });

  final ITransaction transaction;
  final double refundAmount;
  final bool partial;

  /// Set when RRA signed the refund but its receipt did not print: the refund
  /// is done, and [TransactionRefundService.printSignedReceiptAgain] prints
  /// it without signing another.
  final ReceiptSignedNotPrintedException? notPrinted;

  bool get printed => notPrinted == null;
}

/// Stock a refund put back on one stock record, so it can be taken back when
/// the refund itself does not happen.
typedef RestoredStock = ({String stockId, double qty});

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
    Future<void> Function(
      ITransaction transaction,
      ReceiptSignedNotPrintedException signed,
    )?
    printSigned,
  }) : _talker = talker ?? TalkerFlutter.init(),
       _exchange = exchange,
       _signAndPrint = signReceipt ?? _taxControllerSignAndPrint,
       _printSigned = printSigned ?? _taxControllerPrintSigned,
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
    await TaxController(
      object: transaction,
    ).handleReceipt(filterType: filterType);
  }

  /// Prints a receipt RRA already signed (TaxController.handleReceipt with
  /// presentationOnly), never calling RRA.
  final Future<void> Function(
    ITransaction transaction,
    ReceiptSignedNotPrintedException signed,
  )
  _printSigned;

  static Future<void> _taxControllerPrintSigned(
    ITransaction transaction,
    ReceiptSignedNotPrintedException signed,
  ) async {
    await TaxController(object: transaction).handleReceipt(
      filterType: filterTypeForReceiptType(signed.receiptType),
      presentationOnly: true,
      signedResponse: signed.response,
      presentationReceiptForPdf: signed.receipt,
    );
  }

  /// Print again: prints the receipt RRA signed for [transaction] in
  /// [signed]. It never signs another one.
  Future<void> printSignedReceiptAgain(
    ITransaction transaction,
    ReceiptSignedNotPrintedException signed,
  ) => _printSigned(transaction, signed);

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

  /// Puts the refunded lines' stock back and returns what it put back. If a
  /// write fails part way, what was already put back is taken back first.
  Future<List<RestoredStock>> restoreStock({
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
    if (stockLines.isEmpty) return const [];

    final restoreQtys = stockRestoreAmountsForLines(
      lineQtys: [for (final line in stockLines) line.item.qty],
      lineIds: [for (final line in stockLines) line.item.id],
      refundAmount: refundAmount,
      originalTotal: originalTotal,
    );

    final restored = <RestoredStock>[];
    try {
      for (var i = 0; i < stockLines.length; i++) {
        final qty = restoreQtys[i];
        if (qty <= 0) continue;

        await _addStock(stockLines[i].stockId, qty);
        restored.add((stockId: stockLines[i].stockId, qty: qty));
      }
    } catch (_) {
      await undoStockRestore(restored);
      rethrow;
    }
    return restored;
  }

  Future<void> _addStock(String stockId, double qty) => ProxyService.strategy
      .updateStock(stockId: stockId, currentStock: qty, appending: true);

  /// Takes back stock [restoreStock] put back for a refund that did not
  /// happen: RRA did not sign it, or the sale was not marked refunded. The
  /// sale stays refundable, so leaving the stock would add it again on the
  /// next try. Stock is restored before signing because RRA's stock report
  /// sends the new quantity.
  Future<void> undoStockRestore(List<RestoredStock> restored) async {
    for (final line in restored.reversed) {
      try {
        await _addStock(line.stockId, -line.qty);
      } catch (e) {
        _talker.error('Could not take back restored stock ${line.stockId}: $e');
      }
    }
  }

  /// Runs [refund] after [restored] was put back; if it fails, the stock is
  /// taken back before the error goes on. A refund RRA signed but did not
  /// print is a refund, so its stock stays.
  Future<T> _keepStockOnlyIfRefunded<T>(
    List<RestoredStock> restored,
    Future<T> Function() refund,
  ) async {
    try {
      return await refund();
    } catch (_) {
      await undoStockRestore(restored);
      rethrow;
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

    final restored = refundRestoresStock(transaction)
        ? await restoreStock(
            transactionId: transaction.id,
            refundAmount: request.refundAmount,
            originalTotal: originalTotal,
          )
        : const <RestoredStock>[];

    // Without EBM nothing is signed: the refund is the sale marked refunded.
    // If that fails the sale stays refundable, so its stock is taken back.
    final updated = await _keepStockOnlyIfRefunded(
      restored,
      () => persistRefundMetadata(
        transaction: transaction,
        refundAmount: request.refundAmount,
        reason: request.reason,
        method: request.method,
      ),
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

    final restored = receiptType == 'NR'
        ? await restoreStock(
            transactionId: transaction.id,
            refundAmount: refundAmount,
            originalTotal: originalTotal,
          )
        : const <RestoredStock>[];

    final filterType = filterTypeForReceiptType(receiptType);
    // Not signed (refused, no tax server, timeout): the sale stays refundable,
    // so the stock is taken back.
    final notPrinted = await _keepStockOnlyIfRefunded(
      restored,
      () => _signReceipt(transaction, filterType),
    );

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
      notPrinted: notPrinted,
    );
  }

  /// Signs [filterType] for [transaction] with RRA and prints it. Returns
  /// null once printed, or what RRA signed when it did not print, which is
  /// not a failure (see [ReceiptSignedNotPrintedException]): signing again
  /// would make a second receipt at RRA.
  Future<ReceiptSignedNotPrintedException?> _signReceipt(
    ITransaction transaction,
    FilterType filterType,
  ) async {
    try {
      await _signAndPrint(transaction, filterType);
      return null;
    } on ReceiptSignedNotPrintedException catch (e) {
      _talker.warning(e.toString());
      return e;
    }
  }

  /// Legacy full-refund path used by desktop [Refund] widget (always full
  /// amount). Returns what RRA signed when the refund receipt did not print,
  /// else null.
  Future<ReceiptSignedNotPrintedException?> executeLegacyFullRefund({
    required ITransaction transaction,
    required double refundAmount,
    required String receiptType,
  }) async {
    validateCanRefund(transaction);
    await rejectIfExchanged(transaction);
    final originalTotal = transaction.subTotal ?? 0;

    final restored = receiptType == 'NR'
        ? await restoreStock(
            transactionId: transaction.id,
            refundAmount: refundAmount,
            originalTotal: originalTotal,
          )
        : const <RestoredStock>[];

    final filterType = filterTypeForReceiptType(receiptType);
    final notPrinted = await _keepStockOnlyIfRefunded(
      restored,
      () => _signReceipt(transaction, filterType),
    );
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
    return notPrinted;
  }

  /// Signs and prints a receipt copy. Returns what RRA signed when the copy
  /// did not print (the cashier prints it again, never signs another), else
  /// null.
  Future<ReceiptSignedNotPrintedException?> handleReceiptCopy({
    required ITransaction transaction,
    required FilterType filterType,
  }) => _signReceipt(transaction, filterType);
}

/// The [FilterType] that signs or prints a [receiptType] receipt.
FilterType filterTypeForReceiptType(String receiptType) {
  switch (receiptType.trim().toUpperCase()) {
    case 'CS':
      return FilterType.CS;
    case 'CR':
      return FilterType.CR;
    case 'TR':
      return FilterType.TR;
    default:
      return FilterType.NR;
  }
}
