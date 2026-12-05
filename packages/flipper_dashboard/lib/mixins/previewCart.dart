// ignore_for_file: unused_result

import 'package:flipper_models/helperModels/signup_countries.dart';
import 'package:flipper_models/domain/party/party_validation.dart';
import 'dart:async';

import 'package:flipper_dashboard/transaction_item_adder_persist.dart';
import 'package:flipper_dashboard/utils/bounded_concurrency.dart';
import 'package:flipper_dashboard/utils/frame_sync.dart';
import 'package:flipper_dashboard/utils/momo_paid_receipt_hold.dart';
import 'package:flipper_models/helpers/sale_completion_trace.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/utils/ebm_receipt_gate.dart';
import 'package:flipper_dashboard/utils/sale_completion_budget.dart';
import 'package:flipper_models/helperModels/sale_cart_qty_rows.dart';
import 'package:flipper_models/helperModels/sale_completion_helpers.dart';

import 'package:flipper_dashboard/PurchaseCodeForm.dart';
import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/providers/customer_provider.dart';
import 'package:flipper_dashboard/providers/customer_phone_provider.dart';
import 'package:flipper_dashboard/providers/mpos_momo_phone_provider.dart';
import 'package:flipper_dashboard/providers/digital_receipt_provider.dart';
// ignore: unused_import
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/pay_button_provider.dart';
import 'package:flipper_models/providers/selected_provider.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/digital_receipt_service.dart';
import 'package:flipper_services/momo/momo_client.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/flipper_ui.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_models/helpers/default_sale_receipt_type.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:flutter_form_bloc/flutter_form_bloc.dart';
import 'package:flipper_dashboard/utils/sale_agent_completion.dart';
import 'package:flipper_dashboard/utils/sale_receipt_settlement.dart';
import 'package:flipper_dashboard/utils/sale_stock_deduction.dart';
import 'package:flipper_dashboard/utils/stock_validator.dart';
import 'package:flipper_models/sync/utils/rra_stock_reporting.dart';
import 'package:flipper_models/sync/utils/sale_line_pricing.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/cached_pending_cart_transaction_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/providers/pending_cart_sale_session_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:supabase_models/services/turbo_tax_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:flipper_dashboard/transaction_report_cashier_profile.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:supabase_models/brick/models/user.model.dart' as brick_user;
import 'package:supabase_models/brick/repository.dart';

// Stock validation functions have been moved to utils/stock_validator.dart

/// Fetches transaction items for the given transaction ID.
///
/// Scoped by [transaction.id] only. Do not also filter by branch here — the
/// cart stream can show rows while a branch-scoped one-shot returns [] when
/// [ITransaction.branchId] disagrees with the box branch (common after a
/// freshly minted pending cart), which blocked Pay with "Cart is still saving".
Future<List<TransactionItem>> _getTransactionItems({
  required ITransaction transaction,
}) async {
  final items = await ProxyService.getStrategy(Strategy.capella)
      .transactionItems(
        transactionId: transaction.id,
        doneWithTransaction: false,
        active: true,
      );
  return items;
}

/// Give up on the queued cart writes after this long *without the backlog
/// shrinking*.
///
/// Not a guess at how long a cart takes: adds are serialised behind one persist
/// lock, so a 60-line cart legitimately drains for many seconds. A flat deadline
/// punished exactly the big carts it was meant to protect — Pay refused with a
/// dozen writes still in flight and landing normally.
const _cartWriteStallMs = 8000;

/// Ceiling on the whole wait, however well it is progressing.
const _cartWriteCeilingMs = 60000;

/// Poll interval for the in-memory backlog counter (no Ditto, no provider
/// writes — nothing like the display churn the old cart poll caused).
const _cartWriteProgressPollMs = 200;

Map<String, double> _checkoutCartQtyByVariant(WidgetRef ref) {
  return saleLineQtyByVariantId(
    saleCartQtyRowsFromTransactionItems(ref.read(posCartDisplayItemsProvider)),
  );
}

/// Waits for the queued-add backlog to drain, for as long as it keeps shrinking.
///
/// Returns false only when the backlog stops moving — a write that will never
/// finish — not merely because a big cart is taking its time.
Future<bool> awaitQueuedCartWritesWhileProgressing(OptimisticCart cart) async {
  final started = DateTime.now();
  var lastCount = cart.queuedAddCount;
  var lastProgressAt = started;

  while (lastCount > 0) {
    await Future.any([
      cart.whenQueuedAddsSettle(),
      Future<void>.delayed(
        const Duration(milliseconds: _cartWriteProgressPollMs),
      ),
    ]);

    final count = cart.queuedAddCount;
    if (count == 0) return true;

    final now = DateTime.now();
    if (count < lastCount) {
      lastCount = count;
      lastProgressAt = now;
    }
    if (now.difference(lastProgressAt).inMilliseconds >= _cartWriteStallMs) {
      talker.warning(
        'Cart settle: $count queued write(s) stopped making progress after '
        '${now.difference(started).inMilliseconds}ms',
      );
      return false;
    }
    if (now.difference(started).inMilliseconds >= _cartWriteCeilingMs) {
      talker.warning(
        'Cart settle: $count queued write(s) still outstanding at the '
        '${_cartWriteCeilingMs}ms ceiling',
      );
      return false;
    }
  }
  return true;
}

/// Settles the cart for completion, then reads Ditto once.
///
/// This deliberately does **not** wait on [transactionItemsStreamProvider]. The
/// stream exists so a tapped item shows up in the cart immediately; it is a
/// replay of what Ditto has told us, not evidence about whether the sale is safe
/// to complete. Waiting for it to "catch up" made Pay hang on a report that had
/// already done its job, and produced a "still saving" message the cashier could
/// do nothing about — everything they could see was, from their side, saved.
///
/// What Pay actually needs is that every write this session queued has run, and
/// that is a ledger we own: [OptimisticCart.whenQueuedAddsSettle] counts taps
/// whose save has not finished, and [awaitQueuedCartWrites] takes a turn behind
/// the serialized persist queue. Both resolve on their own; neither polls.
///
/// Returns:
/// - the persisted lines (authoritative) once nothing is owed
/// - `[]` when the cart is empty
/// - `null` only when a write we owe never finished, i.e. a line the cashier can
///   see is genuinely not saved and must not be sold
Future<List<TransactionItem>?> _settlePersistedCartForCompletion({
  required WidgetRef ref,
  required ITransaction transaction,
  required String transactionId,
}) async {
  final cartNotifier = ref.read(optimisticCartProvider.notifier);
  final sw = Stopwatch()..start();

  if (_checkoutCartQtyByVariant(ref).isEmpty) {
    final ditto = await _getTransactionItems(transaction: transaction);
    if (ditto.isNotEmpty) {
      cartNotifier.reconcileFromPersistedItems(
        transactionId: transactionId,
        items: ditto,
      );
      return ditto;
    }
    return const <TransactionItem>[];
  }

  // Taps whose save has not run yet (queued two frames back, or still inside
  // the persist), then the write queue itself.
  var settled = await awaitQueuedCartWritesWhileProgressing(cartNotifier);
  if (settled) {
    try {
      await awaitQueuedCartWrites().timeout(
        const Duration(milliseconds: _cartWriteStallMs),
      );
    } on TimeoutException {
      settled = false;
    }
  }

  if (_checkoutCartQtyByVariant(ref).isEmpty) {
    // Cart emptied while we waited (twin-txn / suppression race). Do not
    // complete a sale the operator can no longer see.
    return const <TransactionItem>[];
  }

  final ditto = await _getTransactionItems(transaction: transaction);
  cartNotifier.reconcileFromPersistedItems(
    transactionId: transactionId,
    items: ditto,
  );

  var unsaved = _unsavedCartLines(ref);

  if (settled && unsaved.isNotEmpty) {
    // Nothing is owed — every tap's write has run and the queue is empty — so
    // Ditto holds the whole cart and these ghosts are stale bookkeeping, not
    // unsaved lines. Reconciliation only retires a ghost when the persisted qty
    // for its variant *increases*, so a ghost whose row landed under a
    // different variant id, or at an unchanged qty, survives forever. Blocking
    // on that refused Pay on carts that were completely saved.
    talker.warning(
      'Cart settle: dropping ${unsaved.length} stale ghost line(s) on '
      'txn=$transactionId after every queued write finished '
      '(variants=${unsaved.map((i) => i.variantId).toList()}, '
      'names=${unsaved.map((i) => i.name).toList()}); '
      'Ditto holds ${ditto.length} line(s)',
    );
    for (final line in unsaved) {
      final variantId =
          line.variantId ?? OptimisticCartIds.variantIdOf(line.id);
      if (variantId == null || variantId.isEmpty) continue;
      cartNotifier.clearPendingForVariant(
        transactionId: transactionId,
        variantId: variantId,
      );
    }
    unsaved = _unsavedCartLines(ref);
  }

  logSaleCompletionStage(
    'cart_settle',
    sw.elapsedMilliseconds,
    extra:
        'persisted_lines=${ditto.length} settled=$settled '
        'unsaved_lines=${unsaved.length}',
  );

  // Two independent reasons to proceed, and both must be exhausted before a
  // sale is refused:
  //  - nothing is owed (the ledger drained), so Ditto is the cart; or
  //  - no ghost is left, so nothing the operator can see is missing a row.
  // Only a write we owe that never finished, *and* left a visible line behind,
  // blocks the sale.
  if (settled || unsaved.isEmpty) return ditto;

  return null;
}

/// Cart lines still showing as optimistic ghosts: tapped, but no saved row.
List<TransactionItem> _unsavedCartLines(WidgetRef ref) {
  return ref
      .read(posCartDisplayItemsProvider)
      .where((i) => OptimisticCartIds.isOptimistic(i.id))
      .toList();
}

/// Resolves cart lines for Pay / RRA sign after [_settlePersistedCartForCompletion].
Future<List<TransactionItem>> _resolveTransactionItemsForCompletion({
  required ITransaction transaction,
  required String transactionId,
  List<TransactionItem>? hint,
  required List<TransactionItem> persistedCart,
}) async {
  if (hint != null &&
      hint.isNotEmpty &&
      hint.every((i) => i.transactionId == transactionId) &&
      saleLineQtyMapsMatch(
        saleLineQtyByVariantId(saleCartQtyRowsFromTransactionItems(hint)),
        saleLineQtyByVariantId(
          saleCartQtyRowsFromTransactionItems(persistedCart),
        ),
      )) {
    return List<TransactionItem>.from(hint);
  }
  return persistedCart;
}

const double _tenderEpsilon = 0.0001;

/// Tender lines for completion, reading controller text when [Payment.amount] is unset.
List<PaymentLineForSaleCompletion> paymentLinesForSaleCompletion(
  List<Payment> paymentMethods,
) {
  return paymentMethods.map((p) {
    var amt = p.amount;
    if (amt <= _tenderEpsilon) {
      amt = double.tryParse(p.controller.text.trim()) ?? 0.0;
    }
    return PaymentLineForSaleCompletion(
      amount: amt,
      method: p.method,
      // Only tenders that offer the field can carry a payer; a name left
      // behind by an earlier method choice must not follow to e.g. CASH.
      payerName: paymentMethodSupportsPayerName(p.method)
          ? normalizedPayerName(p.payerName)
          : null,
    );
  }).toList();
}

/// The CREDIT slice of the tender — what the customer is taking on account.
double sumCreditTenderFromPaymentMethods(List<Payment> paymentMethods) {
  final sum = paymentLinesForSaleCompletion(paymentMethods)
      .where((p) => p.method.toUpperCase() == 'CREDIT')
      .fold<double>(0, (s, p) => s + p.amount);
  return sum > _tenderEpsilon ? sum : 0.0;
}

/// The method this sale is recorded under: the first tender line that carries
/// money, else the first line. Null when there are no lines.
///
/// The `paymentType` box key is sticky across sales — the payment rows reset to
/// CASH for each new cart but the key keeps the last method picked — so it
/// must be re-aligned with the rows before completion reads it.
String? primaryPaymentMethodForSaleCompletion(List<Payment> paymentMethods) {
  final lines = paymentLinesForSaleCompletion(paymentMethods);
  if (lines.isEmpty) return null;
  for (final line in lines) {
    final method = line.method.trim();
    if (line.amount > _tenderEpsilon && method.isNotEmpty) return method;
  }
  final first = lines.first.method.trim();
  return first.isEmpty ? null : first;
}

double sumTenderFromPaymentMethods(List<Payment> paymentMethods) {
  final sum = paymentLinesForSaleCompletion(
    paymentMethods,
  ).fold<double>(0, (s, p) => s + p.amount);
  return sum > _tenderEpsilon ? sum : 0.0;
}

/// Resolves how much tender was received when the dedicated "received amount"
/// field is empty or stale (e.g. mobile checkout only updates payment rows, or
/// QuickSellingView auto-filled the received field to the full total while the
/// user underpaid on [PaymentMethodsCard]).
///
/// Also ignores a stale over-tender in payment methods when the field was
/// auto-filled back to the sale total (delete/re-add or cart total change).
double resolveTenderAmountForSaleCompletion({
  required TextEditingController receivedAmountController,
  required List<Payment> paymentMethods,
  required double saleTotal,
}) {
  final fromPayments = sumTenderFromPaymentMethods(paymentMethods);
  final fromReceived =
      double.tryParse(receivedAmountController.text.trim()) ?? 0.0;

  if (fromPayments > _tenderEpsilon && fromReceived > _tenderEpsilon) {
    // Field matches sale total but payment methods still hold a prior tender
    // (e.g. change amount from before the line was deleted and re-added).
    if ((fromReceived - saleTotal).abs() <= _tenderEpsilon &&
        fromPayments > fromReceived + _tenderEpsilon) {
      return fromReceived;
    }
    // Prefer payment rows when the user underpaid there while the field still
    // shows the auto-filled full total.
    return fromPayments;
  }

  if (fromPayments > _tenderEpsilon) return fromPayments;
  if (fromReceived > _tenderEpsilon) return fromReceived;

  return saleTotal > _tenderEpsilon ? saleTotal : 0.0;
}

mixin PreviewCartMixin<T extends ConsumerStatefulWidget>
    on ConsumerState<T>, TransactionMixinOld, TextEditingControllersMixin {
  // Store stream subscription for proper cleanup
  StreamSubscription? _paymentStatusSubscription;
  RealtimeChannel? _paymentStatusChannel;

  // Store timer reference for proper cleanup
  Timer? _paymentTimeout;

  // Track if we're already processing a payment to prevent double-processing
  bool _isProcessingPayment = false;

  /// Stamps each digital-payment attempt so a timer left over from an earlier
  /// attempt (double-tap on Pay) cannot act on the current one's channel.
  int _digitalPaymentAttempt = 0;

  /// A MoMo ticket that is paid but has no receipt yet. Pay on that ticket
  /// issues the receipt instead of charging the customer again.
  final MomoPaidReceiptHold _paidReceiptHold = MomoPaidReceiptHold();

  /// Queues SMS after PDF upload when the digital-receipt toggle is on.
  /// Branch SMS is already required for the toggle to be shown in Quick Selling.
  Future<bool> resolveSendDigitalReceipt(String transactionId) async {
    if (!ref.read(digitalReceiptToggleProvider)) return false;
    await DigitalReceiptService.queueSmsAfterReceiptUpload(transactionId);
    return true;
  }

  void _resetDigitalReceiptToggleAfterSale() {
    if (!mounted) return;
    resetDigitalReceiptToggle(ref);
  }

  /// Clears the persisted customer context once a sale is finalized so the next
  /// transaction starts blank instead of inheriting this sale's name/phone.
  ///
  /// The customer name/phone/TIN live in box local storage and are also cached
  /// in [customerPhoneNumberProvider] (a non-autoDispose [StateProvider] that
  /// only reads the box on first init) and [mposMomoPhoneProvider]. Clearing the
  /// box alone is not enough — those providers retain stale state across sales,
  /// so reset them here too. Mirrors the manual clears in
  /// `_collapseCustomerFields` / `SearchCustomer` / `_clearCustomer`.
  void _clearSaleCustomerContextAfterSale() {
    ProxyService.box.remove(key: 'customerName');
    ProxyService.box.remove(key: 'currentSaleCustomerPhoneNumber');
    ProxyService.box.remove(key: 'customerTin');
    if (!mounted) return;
    ref.read(customerPhoneNumberProvider.notifier).state = null;
    ref.read(mposMomoPhoneProvider.notifier).state = null;
  }

  Future<void> _invokeCompleteTransactionCallback(Function callback) async {
    final result = callback();
    if (result is Future) await result;
  }

  @override
  void dispose() {
    // Cancel timer to prevent it from running after widget disposal
    _paymentTimeout?.cancel();
    _paymentStatusSubscription?.cancel();
    _paymentStatusChannel?.unsubscribe();
    super.dispose();
  }

  /// this method will either preview or completeOrder
  Future<void> placeFinalOrder({
    bool isShoppingFromWareHouse = true,
    required ITransaction transaction,
    required FinanceProvider financeOption,
  }) async {
    if (!isShoppingFromWareHouse) {
      /// here we just navigate to Quick setting to preview what's on cart
      /// just return as nothing to be done.
      return;
    }

    /// the code is reviewing the cart while shopping as external party e.g a sub branch
    /// shopping to main warehouse

    try {
      String deliveryNote = deliveryNoteCotroller.text;

      final items = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            branchId: ProxyService.box.getBranchId()!,
            transactionId: transaction.id,
            doneWithTransaction: false,
            active: true,
          );

      /// previewingCart start with state false then if is true then we are previewing stop completing the order
      if (items.isEmpty) {
        // ref.read(toggleProvider.notifier).state = false;
        return;
      }

      final supplier = ref.read(selectedSupplierProvider);
      if (supplier == null || supplier.serverId == null) {
        throw Exception(FlipperL10n.current.orderingSelectSupplierFirst);
      }

      // ignore: unused_local_variable
      String orderId = await ProxyService.getStrategy(Strategy.capella)
          .createStockRequest(
            items,
            mainBranchId: supplier.id,
            mainBranchName: supplier.name,
            subBranchId: ProxyService.box.getBranchId()!,
            deliveryNote: deliveryNote,
            orderNote: null,
            financingId: financeOption.id,
          );
      await _markItemsAsDone(items, transaction);
      await _changeTransactionStatus(transaction: transaction);
      await _refreshTransactionItems(transactionId: transaction.id);
    } catch (e, s) {
      talker.info(e);
      talker.error(s);
      rethrow;
    }
  }

  FutureOr<void> _changeTransactionStatus({
    required ITransaction transaction,
  }) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).updateTransaction(transaction: transaction, status: ORDERING);
  }

  Future<void> _markItemsAsDone(
    List<TransactionItem> items,
    dynamic pendingTransaction,
  ) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).markItemAsDoneWithTransaction(
      isDoneWithTransaction: true,
      inactiveItems: items,
      ignoreForReport: false,
      pendingTransaction: pendingTransaction,
    );
  }

  Future<void> _refreshTransactionItems({required String transactionId}) async {
    ref.refresh(transactionItemsProvider(transactionId: transactionId));
  }

  Future<void> applyDiscount(ITransaction transaction) async {
    final capella = ProxyService.getStrategy(Strategy.capella);
    final items = await capella.transactionItems(
      branchId: ProxyService.box.getBranchId()!,
      transactionId: transaction.id,
      doneWithTransaction: false,
      active: true,
    );

    final discountRate = double.tryParse(discountController.text) ?? 0;
    if (discountRate <= 0 || items.isEmpty) return;

    // Price every line first (pure), then persist with a bounded window. Done
    // one await at a time this cost one Ditto round trip per line, so a 100-line
    // cart paid for 100 of them before Pay could even reach the tax call.
    var netTotal = 0.0;
    final pricings = <String, SaleLinePricing>{};
    for (final item in items) {
      final pricing = SaleLinePricing.compute(
        unitPrice: item.price.toDouble(),
        qty: item.qty.toDouble(),
        dcRt: discountRate,
        taxTyCd: item.taxTyCd ?? 'B',
        taxPercentage: item.taxPercentage?.toDouble() ?? 18.0,
      );
      netTotal += pricing.subtotalNet;
      pricings[item.id] = pricing;
      // Keep in-memory lines aligned when callers reuse a completion hint.
      item.dcRt = pricing.dcRt;
      item.dcAmt = pricing.dcAmt;
      item.discount = pricing.discount;
      item.totAmt = pricing.totAmt;
      item.taxAmt = pricing.taxAmt;
      item.taxblAmt = pricing.taxblAmt;
    }

    await forEachBounded(items, (item) async {
      final pricing = pricings[item.id]!;
      await capella.updateTransactionItem(
        transactionItemId: item.id,
        ignoreForReport: false,
        dcRt: pricing.dcRt,
        dcAmt: pricing.dcAmt,
        discount: pricing.discount,
        totAmt: pricing.totAmt,
        taxAmt: pricing.taxAmt,
        taxblAmt: pricing.taxblAmt,
        // Discount fields trip `affectsLineTotals`, so each line update was
        // running _recalculateTransactionSubTotal: a full SELECT of every line
        // in the cart plus a transaction write, per line — O(N²) for one Pay.
        // Those intermediate values were wrong anyway (that recalc sums
        // price*qty, ignoring the discount being applied) and were overwritten
        // by the authoritative `subTotal: netTotal` write below.
        skipParentSaleSubtotalRecalc: true,
      );
    });

    await capella.updateTransaction(
      transaction: transaction,
      cashReceived: ProxyService.box.getCashReceived(),
      subTotal: netTotal,
    );
    transaction.subTotal = netTotal;
  }

  Future<bool> startCompleteTransactionFlow({
    required String transactionId,
    required Function completeTransaction,
    required List<Payment> paymentMethods,
    ITransaction? transactionHint,

    /// When non-null and every row belongs to [transactionId], skips an extra Ditto load.
    List<TransactionItem>? transactionItemsHint,
    bool immediateCompletion = false,
    Function? onPaymentConfirmed,

    /// Sum of non-credit payments already persisted for this transaction
    /// (prior installments on a resumed loan/layaway). Pass 0 for a fresh sale.
    double overrideAlreadyPaid = 0.0,
    Function(String)? onPaymentFailed,

    /// Preloaded attached customer (e.g. mobile checkout UI already resolved it).
    Customer? attachedCustomerHint,

    /// False when the host confirms the sale itself (mobile success screen).
    /// Loan and pending-review outcomes still show: that screen doesn't say so.
    bool showSuccessSnackBar = true,
  }) async {
    // Store original stock quantities for potential rollback
    final Map<String, double> originalStockQuantities = {};
    var allowSellingBelowStock = false;
    String? completionCashierName;
    bool transactionWasMarkedCompleted = false;
    final flowWatch = Stopwatch()..start();
    SaleCompletionTrace.begin();
    final capella = ProxyService.getStrategy(Strategy.capella);

    try {
      // Staff cannot complete payment — Send to Till only.
      if (!ref.read(canCollectPosPaymentProvider)) {
        talker.warning(
          'Blocked sale completion: user lacks till payment role | '
          'userId=${ProxyService.box.getUserId()} | '
          '(see prior "POS till role decision" log for full breakdown)',
        );
        throw Exception(FlipperL10n.current.cartPaymentsAtTillSendToManager);
      }

      // Settling a queued till ticket: complete THAT ticket, not the collector's
      // own pending cart. The desktop checkout is bound to
      // [pendingTransactionStreamProvider], which can hand completion the
      // operator's empty pending-cart id during the settling hand-off.
      final settlingTicket = ref.read(effectiveSettlingTillTicketProvider);
      if (settlingTicket != null &&
          settlingTicket.transactionId.isNotEmpty &&
          settlingTicket.transactionId != transactionId) {
        talker.info(
          'Settling: redirecting completion from $transactionId to '
          '${settlingTicket.transactionId}',
        );
        transactionId = settlingTicket.transactionId;
        transactionHint = ref
            .read(transactionByIdProvider(settlingTicket.transactionId))
            .value;
      }

      // MoMo already took this ticket's money and only its receipt is
      // missing: issue it, and do not send a second payment request.
      if (_resumePaidSaleReceipt(transactionId)) return true;

      String branchIdInt = ProxyService.box.getBranchId()!;

      final resolveSw = Stopwatch()..start();
      ITransaction? resolved;
      if (transactionHint != null && transactionHint.id == transactionId) {
        resolved = transactionHint;
      } else {
        resolved = await capella.getTransaction(
          id: transactionId,
          branchId: branchIdInt,
        );
        resolved ??= await capella.getTransaction(
          id: transactionId,
          branchId: branchIdInt,
        );
      }
      logSaleCompletionStage(
        'resolve_transaction',
        resolveSw.elapsedMilliseconds,
        extra: 'total_ms=${flowWatch.elapsedMilliseconds}',
      );

      if (resolved == null) {
        throw Exception(FlipperL10n.current.cartTransactionNotFound);
      }
      final transaction = resolved;

      final cashierSw = Stopwatch()..start();
      // Denormalize cashier name once at completion time to avoid per-row lookups in reports.
      final currentUserId = ProxyService.box.getUserId();
      if (currentUserId != null && currentUserId.trim().isNotEmpty) {
        try {
          final repo = Repository();
          // Try local cache first (offline), then remote when available.
          final q = Query(where: [Where('id').isExactly(currentUserId)]);
          final local = await repo.get<brick_user.User>(
            policy: OfflineFirstGetPolicy.localOnly,
            query: q,
          );
          brick_user.User? u = local.isNotEmpty ? local.first : null;
          if (u != null) {
            completionCashierName =
                TransactionReportCashierProfile.displayNameFromUserRow(
                  name: u.name,
                  email: u.key,
                );
          }
        } catch (_) {
          // Best-effort: completion should still work offline.
        }
      }
      logSaleCompletionStage(
        'cashier_lookup',
        cashierSw.elapsedMilliseconds,
        extra: 'total_ms=${flowWatch.elapsedMilliseconds}',
      );
      final isValid = formKey.currentState?.validate() ?? true;
      if (!isValid) return false;

      if (paymentMethods.length > 1) {
        final missingIndices = <int>[];
        final invalidIndices = <int>[];
        final zeroAmountIndices = <int>[];
        for (var i = 0; i < paymentMethods.length; i++) {
          final text = paymentMethods[i].controller.text.trim();
          if (text.isEmpty) {
            missingIndices.add(i + 1);
            continue;
          }
          final parsed = double.tryParse(text);
          if (parsed == null || !parsed.isFinite || parsed < 0) {
            invalidIndices.add(i + 1);
            continue;
          }
          // With multiple methods, every line must carry a real share (not 0).
          if (parsed <= 0.01) {
            zeroAmountIndices.add(i + 1);
          }
        }
        if (missingIndices.isNotEmpty ||
            invalidIndices.isNotEmpty ||
            zeroAmountIndices.isNotEmpty) {
          final l10n = FlipperL10n.current;
          final parts = <String>[];
          if (missingIndices.isNotEmpty) {
            parts.add(l10n.cartSplitEnterAmountFor(missingIndices.join(', ')));
          }
          if (invalidIndices.isNotEmpty) {
            parts.add(
              l10n.cartSplitFixInvalidAmountFor(invalidIndices.join(', ')),
            );
          }
          if (zeroAmountIndices.isNotEmpty) {
            parts.add(
              l10n.cartSplitAmountAboveZeroFor(zeroAmountIndices.join(', ')),
            );
          }
          final message = l10n.cartSplitMultipleMethodsInUse(parts.join('; '));
          if (mounted && context.mounted) {
            showCustomSnackBarUtil(
              context,
              message,
              backgroundColor: Colors.red,
              showCloseButton: true,
            );
          }
          ref.read(payButtonStateProvider.notifier).stopLoading();
          return false;
        }
      }

      // CREDIT (loan) payments require an attached customer for tracking.
      final hasCreditPayment = paymentMethods.any(
        (p) => p.method == "CREDIT" && p.amount > 0,
      );
      if (hasCreditPayment) {
        final hasCustomer =
            (transaction.customerName != null &&
                transaction.customerName!.isNotEmpty) ||
            (transaction.customerPhone != null &&
                transaction.customerPhone!.isNotEmpty) ||
            transaction.customerId != null;

        if (!hasCustomer) {
          if (mounted && context.mounted) {
            showCustomSnackBarUtil(
              context,
              FlipperL10n.current.cartCreditNeedsCustomer,
              backgroundColor: Colors.red,
              showCloseButton: true,
            );
          }
          ref.read(payButtonStateProvider.notifier).stopLoading();
          return false;
        }
      }

      // Validate stock levels before proceeding
      final itemsSw = Stopwatch()..start();
      // Settling a queued till ticket: its original lines were persisted by the
      // staff who created it, and anything the collector added goes through
      // the same write ledger as a normal cart. So wait on that ledger, then
      // read the ticket's lines directly instead of polling for a display/Ditto
      // qty match — the poll can never converge here because the cart is
      // scoped to the ticket's branch.
      // Reuse the settling snapshot captured at the top of this flow. Re-reading
      // the provider here would let an asynchronously cleared settling state
      // flip this ticket back to normal cart polling (which never converges for
      // a settling ticket) after completion was already redirected to it.
      final settling = settlingTicket;
      final bool isSettlingThisTicket =
          settling != null && settling.transactionId == transactionId;
      final List<TransactionItem>? persistedCart;
      var settlingLinesMissing = false;
      if (isSettlingThisTicket) {
        // Read with the exact branch the settling display used (captured at
        // collect time) so the fetch resolves the same rows shown on screen.
        final settlingBranchId =
            (settling.branchId != null && settling.branchId!.isNotEmpty)
            ? settling.branchId!
            : (transaction.branchId != null && transaction.branchId!.isNotEmpty
                  ? transaction.branchId!
                  : ProxyService.box.getBranchId()!);
        final cartNotifier = ref.read(optimisticCartProvider.notifier);
        var addsSettled = await awaitQueuedCartWritesWhileProgressing(
          cartNotifier,
        );
        if (addsSettled) {
          try {
            await awaitQueuedCartWrites().timeout(
              const Duration(milliseconds: _cartWriteStallMs),
            );
          } on TimeoutException {
            addsSettled = false;
          }
        }
        final items = await ProxyService.getStrategy(Strategy.capella)
            .transactionItems(
              branchId: settlingBranchId,
              transactionId: transactionId,
              doneWithTransaction: false,
              active: true,
            );
        cartNotifier.reconcileFromPersistedItems(
          transactionId: transactionId,
          items: items,
        );
        // null = a line the collector added never saved; block like a normal
        // cart rather than charge for less than the customer is taking.
        persistedCart = addsSettled && items.isNotEmpty ? items : null;
        settlingLinesMissing = settlingTicketLinesMissing(
          settling: settling,
          hasActiveLines: items.isNotEmpty,
          ticketSubTotal: transaction.subTotal,
        );
      } else {
        persistedCart = await _settlePersistedCartForCompletion(
          ref: ref,
          transaction: transaction,
          transactionId: transactionId,
        );
      }
      if (persistedCart == null &&
          settlingLinesMissing &&
          _unsavedCartLines(ref).isEmpty) {
        // The ticket row synced here but its lines are still on the device
        // that created it. Nothing on this till is unsaved, so say what is
        // actually missing.
        talker.warning(
          'Sale completion blocked: settling ticket has no lines on this '
          'device txn=$transactionId subTotal=${transaction.subTotal}',
        );
        if (mounted && context.mounted) {
          showCustomSnackBarUtil(
            context,
            FlipperL10n.current.ticketLinesSyncing,
            backgroundColor: Colors.orange,
            showCloseButton: true,
          );
        }
        ref.read(payButtonStateProvider.notifier).stopLoading();
        return false;
      }
      if (persistedCart == null) {
        // `null` now means one thing only: a write this session queued never
        // finished, so a line the cashier can see has no saved row. Name it —
        // the old "cart is still saving" told them to wait for something they
        // had no way to observe or influence.
        final unsaved = _unsavedCartLines(ref);
        final names = unsaved
            .map((i) => i.name.trim())
            .where((n) => n.isNotEmpty)
            .toList();
        talker.warning(
          'Sale completion blocked: queued cart writes did not finish '
          'txn=$transactionId unsaved=${unsaved.length} '
          'names=${names.take(5).toList()} '
          'displayCount=${ref.read(posCartDisplayItemsProvider).length}',
        );
        if (mounted && context.mounted) {
          final l10n = FlipperL10n.current;
          final message = names.isEmpty
              ? l10n.cartUnsavedOneItem
              : names.length == 1
              ? l10n.cartUnsavedNamed(names.first)
              : names.length == 2
              ? l10n.cartUnsavedTwo(names[0], names[1])
              : l10n.cartUnsavedMany(names[0], names[1], '${names.length - 2}');
          showCustomSnackBarUtil(
            context,
            message,
            backgroundColor: Colors.orange,
            showCloseButton: true,
          );
        }
        ref.read(payButtonStateProvider.notifier).stopLoading();
        return false;
      }
      if (persistedCart.isEmpty) {
        talker.warning(
          'Sale completion blocked: empty cart for transaction $transactionId',
        );
        if (mounted && context.mounted) {
          showCustomSnackBarUtil(
            context,
            FlipperL10n.current.cartAddItemsBeforeReview,
            backgroundColor: Colors.orange,
            showCloseButton: true,
          );
        }
        ref.read(payButtonStateProvider.notifier).stopLoading();
        return false;
      }

      // Persist cart % discount onto Capella lines + subTotal before totals/Pay.
      // Reload lines (and drop hint) so completion uses dcAmt/tax fields.
      final discountRate = double.tryParse(discountController.text) ?? 0;
      var cartForCompletion = persistedCart;
      if (discountRate > 0) {
        await applyDiscount(transaction);
        transactionItemsHint = null;
        cartForCompletion = await capella.transactionItems(
          branchId: transaction.branchId ?? ProxyService.box.getBranchId()!,
          transactionId: transactionId,
          doneWithTransaction: false,
          active: true,
        );
      }

      final transactionItems = await _resolveTransactionItemsForCompletion(
        transaction: transaction,
        transactionId: transactionId,
        hint: transactionItemsHint,
        persistedCart: cartForCompletion,
      );
      logSaleCompletionStage(
        'load_transaction_items',
        itemsSw.elapsedMilliseconds,
        extra:
            'count=${transactionItems.length} '
            'total_ms=${flowWatch.elapsedMilliseconds}',
      );
      if (transactionItems.isEmpty) {
        talker.warning(
          'Sale completion blocked: no line items for transaction $transactionId',
        );
        if (mounted && context.mounted) {
          showCustomSnackBarUtil(
            context,
            FlipperL10n.current.cartAddItemsBeforeReview,
            backgroundColor: Colors.orange,
            showCloseButton: true,
          );
        }
        ref.read(payButtonStateProvider.notifier).stopLoading();
        return false;
      }
      // Services keep no stock: leave them out of stock validation. Same
      // predicate as the POS tile, so a tappable service never fails here.
      final itemsToValidate = transactionItems
          .where((item) => !isServiceItemType(item.itemTyCd))
          .toList();

      final stockCheckSw = Stopwatch()..start();
      final saleSettingsSvc = locator<SettingsService>();
      allowSellingBelowStock = await saleSettingsSvc.isAllowSellingBelowStock();

      if (!allowSellingBelowStock) {
        final outOfStockItems = await validateStockQuantity(itemsToValidate);
        if (outOfStockItems.isNotEmpty) {
          if (mounted) {
            await showOutOfStockDialog(context, outOfStockItems);
          }
          ref.read(payButtonStateProvider.notifier).stopLoading();
          return false;
        }
      }
      logSaleCompletionStage(
        'stock_validation',
        stockCheckSw.elapsedMilliseconds,
        extra:
            'lines=${itemsToValidate.length} '
            'allow_below_stock=$allowSellingBelowStock',
      );

      final proformaSw = Stopwatch()..start();
      final bool isProformaOrTraining =
          await TurboTaxService.handleProformaOrTrainingMode();
      logSaleCompletionStage(
        'proforma_training_check',
        proformaSw.elapsedMilliseconds,
      );

      final receiptTypeForStock = getFilterType(
        transactionType: transaction.receiptType,
      ).name;
      final stockIoSarTyCd = resolveRraStockIoSarTyCd(
        receiptType: receiptTypeForStock,
      );

      if (!isProformaOrTraining) {
        final snapshotSw = Stopwatch()..start();
        await persistPreSaleStockSnapshot(
          transactionItems: transactionItems,
          transactionId: transactionId,
        );
        logSaleCompletionStage(
          'pre_sale_stock_snapshot',
          snapshotSw.elapsedMilliseconds,
          extra: 'total_ms=${flowWatch.elapsedMilliseconds}',
        );
        // Local stock decrement runs after RRA sign via [awaitPostSaleStockDeduction]
        // so Pay stays within the 5s budget (Ditto write queue was blocking ~30s+).
      }

      Future<void> awaitPostSaleStockDeduction() {
        return runLocalStockDeductionThenScheduleRra(
          transactionItems: transactionItems,
          allowSellingBelowStock: allowSellingBelowStock,
          isProformaOrTraining: isProformaOrTraining,
          transactionId: transactionId,
          transaction: transaction,
          receiptType: receiptTypeForStock,
          sarTyCd: stockIoSarTyCd,
        );
      }

      // update this transaction as completed

      final isCurrencyDecimal = saleSettingsSvc.isCurrencyDecimal;

      // Compute final subtotal using item discounts (dcAmt) if present.
      // NOTE: `applyDiscount()` persists discounts to items + transaction.subTotal.
      // We must not overwrite it here with a pre-discount recomputation.
      final double finalSubTotal = transactionItems.fold(0.0, (sum, item) {
        final lineGross = (item.price.toDouble() * item.qty.toDouble());
        final lineDiscount = (item.dcAmt ?? 0).toDouble();
        final lineNet = lineGross - lineDiscount;
        final rounded = isCurrencyDecimal
            ? lineNet.roundToTwoDecimalPlaces()
            : lineNet.roundToDouble();
        return sum + rounded;
      });

      transaction.subTotal = finalSubTotal;

      final amount = resolveTenderAmountForSaleCompletion(
        receivedAmountController: receivedAmountController,
        paymentMethods: paymentMethods,
        saleTotal: finalSubTotal,
      );
      ProxyService.box.writeString(
        key: 'receivedAmount',
        value: amount.toString(),
      );
      final discount = double.tryParse(discountController.text) ?? 0;

      final box = ProxyService.box;
      final String branchId = box.getBranchId()!;
      // Downstream (collectPayment, RRA pmtTyCd) reads the box, so align it
      // with the rows being charged rather than the last method ever picked.
      final chargedMethod = primaryPaymentMethodForSaleCompletion(
        paymentMethods,
      );
      if (chargedMethod != null) {
        box.writeString(key: 'paymentType', value: chargedMethod);
        box.writeString(
          key: 'pmtTyCd',
          value: box.paymentMethodCode(chargedMethod),
        );
      }
      final paymentType = box.paymentType() ?? "Cash";

      if (!isValid) return false;

      final digitalFlagSw = Stopwatch()..start();
      final isDigitalPaymentEnabled = await ProxyService.getStrategy(
        Strategy.capella,
      ).isBranchEnableForPayment(currentBranchId: branchId, fetchRemote: false);
      logSaleCompletionStage(
        'digital_payment_flag',
        digitalFlagSw.elapsedMilliseconds,
      );

      final customerSw = Stopwatch()..start();
      Customer? customer = await _resolveAttachedCustomerForSale(
        transaction: transaction,
        hint: attachedCustomerHint,
        fetchIfMissing:
            hasCreditPayment ||
            isDigitalPaymentEnabled ||
            (transaction.customerId != null &&
                transaction.customerId!.isNotEmpty),
      );

      logSaleCompletionStage(
        'resolve_customer',
        customerSw.elapsedMilliseconds,
        extra: 'found=${customer != null}',
      );

      final String? ticketName =
          customer?.custNm ??
          transaction.customerName ??
          (mounted ? ref.read(customerNameControllerProvider).text : null);

      if (isDigitalPaymentEnabled && !immediateCompletion) {
        // Process digital payment only if immediateCompletion is false
        await _processDigitalPayment(
          customer: customer,
          transaction: transaction,
          amount: amount,
          discount: discount,
          branchId: branchId,
          paymentMethods: paymentMethods,
          completeTransaction: completeTransaction,
          paymentType: paymentType,
          onPaymentConfirmed: onPaymentConfirmed,
          onPaymentFailed: onPaymentFailed,
          ticketName: ticketName,
          finalSubTotal: finalSubTotal,
          completionCashierName: completionCashierName,
          transactionItems: transactionItems,
          allowSellingBelowStock: allowSellingBelowStock,
          isProformaOrTraining: isProformaOrTraining,
          receiptTypeForStock: receiptTypeForStock,
          stockIoSarTyCd: stockIoSarTyCd,
          overrideAlreadyPaid: overrideAlreadyPaid,
        );
        talker.debug(
          '[sale_completion_timing] flow_total_until_waiting_payment_ms=${flowWatch.elapsedMilliseconds}',
        );
        // Return true to indicate we're waiting for payment confirmation
        // Bottom sheet should NOT close yet
        return true;
      } else {
        // Process cash payment or skip digital payment if immediateCompletion is true
        final finalStepSw = Stopwatch()..start();
        await _finalStepInCompletingTransaction(
          customer: customer,
          transaction: transaction,
          amount: amount,
          paymentMethods: paymentMethods,
          discount: discount,
          paymentType: paymentType,
          ticketName: ticketName,
          preloadedLineItemsForCollectPayment: transactionItems,
          skipCollectPaymentTransactionPersist: true,
          completeTransaction: () async {
            final mark = await markTransactionAsCompleted(
              transaction: transaction,
              finalSubTotal: finalSubTotal,
              paymentMethods: paymentMethods,
              ticketName: ticketName,
              cashierName: completionCashierName,
              lineItemsForAgentCommission: transactionItems,
              deferPaymentPersist: true,
              overrideAlreadyPaid: overrideAlreadyPaid,
            );
            transactionWasMarkedCompleted = true;
            // Ticket Review + Handover workflow: for a fully-paid sale, stock
            // deduction (local + RRA) is deferred to the Stock Manager's
            // handover step, alongside tax signing + receipt. Loans/parked and
            // workflow-off sales deduct now, as before.
            final reviewWorkflowDefersStock =
                ProxyService.settings.enableTicketReviewWorkflow &&
                !mark.wasLoan;
            if (!reviewWorkflowDefersStock) {
              // Awaited here, so it is the operator's wait despite the
              // "deferred" name — the trace must say so.
              // Not awaited: on a 60-line cart this took 131s of a 215s
              // Pay, writing stock per line through the same congested store
              // the cart writes go through. The sale is recorded and the money
              // collected by this point, so holding the till while stock rows
              // drain buys the operator nothing they can act on. It still runs,
              // and still reports its own timing when it lands.
              final stockSw = Stopwatch()..start();
              unawaited(
                awaitPostSaleStockDeduction()
                    .then((_) {
                      talker.debug(
                        '[sale_completion_timing] '
                        'post_sale_stock_deduction_ms='
                        '${stockSw.elapsedMilliseconds} deferred_after_ui=true',
                      );
                    })
                    .catchError((Object e, StackTrace st) {
                      talker.error('Post-sale stock deduction failed: $e', st);
                    }),
              );
            }
            final deferredPayments = mark.deferredPayments;
            if (deferredPayments != null && deferredPayments.isNotEmpty) {
              await _persistSalePaymentLines(
                capella: capella,
                transactionId: transaction.id,
                payments: deferredPayments,
                replacePriorRows: mark.replacesPriorPayments,
              );
            }
            _clearSaleCustomerContextAfterSale();
            // Empty the cart and drop the completing lock *before* snackbar /
            // stopLoading. Otherwise the operator can tap products onto the
            // just-sent ticket while the old cart is still on screen.
            final clearSw = Stopwatch()..start();
            try {
              await _invokeCompleteTransactionCallback(completeTransaction);
            } catch (e, s) {
              talker.error('Error in completeTransaction callback: $e', s);
            }
            logSaleCompletionStage('clear_cart', clearSw.elapsedMilliseconds);
            // Let the checkout header rebuild with the new cached Txn ID before
            // the toast paints — otherwise the message appears on the old id.
            // Bounded: a backgrounded window produces no frames, and this must
            // never gate the release of the Pay spinner below.
            if (mounted) {
              await awaitNextFrameOrSkip();
            }
            if (mounted &&
                context.mounted &&
                (showSuccessSnackBar || mark.wasLoan || mark.isPendingReview)) {
              showCustomSnackBarUtil(
                context,
                mark.wasLoan
                    ? FlipperL10n.current.cartPaymentParkedAsLoan
                    : mark.isPendingReview
                    ? FlipperL10n.current.cartSentForReview
                    : FlipperL10n.current.cartPaymentSuccessful,
                backgroundColor: mark.wasLoan
                    ? Colors.orange
                    : mark.isPendingReview
                    ? Colors.blue
                    : Colors.green,
                showCloseButton: true,
              );
            }
            // Releasing the spinner needs no BuildContext — only the toast
            // does. Bundling them meant a defunct context left the button
            // spinning on a sale that had completed, printed and cleared.
            if (mounted) {
              ref.read(payButtonStateProvider.notifier).stopLoading();
            }
            _resetDigitalReceiptToggleAfterSale();
          },
        );
        logSaleCompletionStage('final_step', finalStepSw.elapsedMilliseconds);
        talker.debug(
          '[sale_completion_timing] flow_total_sync_completion_ms=${flowWatch.elapsedMilliseconds}',
        );
        logSaleCompletionOverBudget(
          elapsedMs: flowWatch.elapsedMilliseconds,
          source: 'preview_cart_sync',
        );
        // Return false to indicate payment is complete
        // Bottom sheet will close after user confirmation
        return false;
      }
    } catch (e, s) {
      talker.error("Error in complete transaction flow: $e", s);

      if (!transactionWasMarkedCompleted) {
        ProxyService.box.remove(key: rraSaleStockSnapshotBoxKey(transactionId));
        // Rollback stock quantities
        for (var entry in originalStockQuantities.entries) {
          final stockId = entry.key;
          final originalStock = entry.value;
          await capella.updateStock(
            stockId: stockId,
            currentStock: originalStock,
            rsdQty: originalStock,
          );
        }
        await capella.updateTransaction(
          transactionId: transactionId,
          status: PENDING,
          cashReceived: ProxyService.box.getCashReceived(),
        );
      }

      if (mounted) {
        ref.read(payButtonStateProvider.notifier).stopLoading();
      }
      String errorMessage = e
          .toString()
          .split('Caught Exception: ')
          .last
          .replaceAll("Exception: ", "");
      _handlePaymentError(errorMessage, s, context);
      rethrow;
    } finally {
      // Deferred stock / receipt work runs after this returns; it is not part
      // of the operator's wait and must not land in this sale's breakdown.
      SaleCompletionTrace.end();
    }
  }

  Future<void> _persistSalePaymentLines({
    required DatabaseSyncInterface capella,
    required String transactionId,
    required List<PaymentLineForSaleCompletion> payments,
    required bool replacePriorRows,
  }) async {
    final paySw = Stopwatch()..start();
    try {
      await saveSalePaymentRows(
        sync: capella,
        transactionId: transactionId,
        payments: payments,
        replacePriorRows: replacePriorRows,
      );
    } catch (e, s) {
      talker.error('Deferred sale payment persist failed: $e', s);
    }
    logSaleCompletionStage(
      'save_payments',
      paySw.elapsedMilliseconds,
      extra: 'deferred_after_ui=true',
    );
  }

  /// Returns loan flag and optional payment lines when [deferPaymentPersist] is true.
  ///
  /// [overrideAlreadyPaid] is the sum of non-credit payments already persisted
  /// for this transaction (prior installments on a resumed loan/layaway). Pass 0
  /// (the default) for a fresh sale.
  Future<
    ({
      bool wasLoan,
      bool isPendingReview,
      List<PaymentLineForSaleCompletion>? deferredPayments,
      bool replacesPriorPayments,
    })
  >
  markTransactionAsCompleted({
    required ITransaction transaction,
    required double finalSubTotal,
    required List<Payment> paymentMethods,
    String? ticketName,
    String? cashierName,
    List<TransactionItem>? lineItemsForAgentCommission,
    bool deferPaymentPersist = false,
    double overrideAlreadyPaid = 0.0,
  }) async {
    final capella = ProxyService.getStrategy(Strategy.capella);

    final paymentLines = paymentLinesForSaleCompletion(paymentMethods);

    // Resumed loans: if the caller omitted prior paid, recover it from the
    // ticket. cashReceived is normally prior-only; after an older collectPayment
    // path it may already be prior+tender — strip the current tender in that case.
    final priorPaid = () {
      if (overrideAlreadyPaid > 0.0001) return overrideAlreadyPaid;
      if (transaction.isLoan != true) return 0.0;
      final loanCash = transaction.cashReceived ?? 0.0;
      if (loanCash <= 0.0001) return 0.0;
      final tenderSum = paymentLines.fold<double>(0, (s, p) => s + p.amount);
      if (tenderSum > 0.0001 && loanCash > tenderSum + 0.0001) {
        return loanCash - tenderSum;
      }
      return loanCash;
    }();

    final derived = deriveSaleCompletionState(
      transactionCashReceived: transaction.cashReceived ?? 0,
      finalSubTotal: finalSubTotal,
      paymentMethods: paymentLines,
      priorAlreadyPaidNonCredit: priorPaid,
    );

    final paymentsToPersist = normalizePaymentLinesToSaleTotal(
      paymentMethods: paymentLines,
      saleTotal: finalSubTotal,
      shouldBeLoan: derived.shouldBeLoan,
    );
    // The first row written clears the sale's earlier rows, so a retried
    // completion does not leave a second copy of every tender beside these
    // (as Bar's settle does). Not on a resumed loan: its rows are the earlier
    // installments, which the balance is read from.
    final replacePriorRows = priorPaid <= 0.0001 && transaction.isLoan != true;

    // Ticket Review + Handover workflow (opt-in per business): redirect a
    // fully-paid ticket to PENDING_REVIEW instead of COMPLETE so it stays
    // visible in the Review Queue. Only the persisted status changes here —
    // `derived.status` is still used above/below for loan/remaining-balance
    // math, which must not be affected by the review gate.
    final ticketReviewWorkflowEnabledForMark =
        ProxyService.settings.enableTicketReviewWorkflow;
    final persistedStatus = applyTicketReviewWorkflowRedirect(
      derivedStatus: derived.status,
      ticketReviewWorkflowEnabled: ticketReviewWorkflowEnabledForMark,
    );
    talker.debug(
      '[ticket_review_workflow] markTransactionAsCompleted: '
      'ticketReviewWorkflowEnabled=$ticketReviewWorkflowEnabledForMark '
      'derivedStatus=${derived.status} persistedStatus=$persistedStatus '
      'transactionId=${transaction.id}',
    );

    final commSw = Stopwatch()..start();
    final hasAgentCommissionHints =
        (transaction.attributedAgentUserId?.isNotEmpty ?? false) ||
        transaction.agentCommissionType != null ||
        transaction.agentCommissionValue != null;
    if (hasAgentCommissionHints) {
      if (transaction.attributedAgentUserId?.isNotEmpty ?? false) {
        applyAgentCommissionForSaleCompletionInMemory(
          transaction: transaction,
          finalSubTotal: finalSubTotal,
          preloadedLineItems: lineItemsForAgentCommission,
        );
      } else {
        await finalizeAgentCommissionForSaleCompletion(
          transaction: transaction,
          finalSubTotal: finalSubTotal,
          preloadedLineItems: lineItemsForAgentCommission,
        );
      }
    }
    logSaleCompletionStage(
      'agent_commission',
      commSw.elapsedMilliseconds,
      extra: 'has_hints=$hasAgentCommissionHints',
    );

    // The pending cart was minted with whatever sale mode was active when it
    // was created (and older carts were minted as "TS" unconditionally).
    // Re-resolve it here so the persisted code matches what this completion
    // actually reports to EBM — a normal sale must never land as TS/PS.
    // Refund/copy/cash-book codes are authored deliberately, so leave those.
    final storedReceiptType = (transaction.receiptType ?? '').trim();
    if (storedReceiptType.isEmpty ||
        pendingSaleReceiptTypes.contains(storedReceiptType)) {
      transaction.receiptType = getFilterType(
        transactionType: storedReceiptType,
      ).name;
    }

    final markSw = Stopwatch()..start();
    final now = DateTime.now();
    final txnSw = Stopwatch()..start();
    await capella.updateTransaction(
      transaction: transaction,
      status: persistedStatus,
      isLoan: derived.shouldBeLoan,
      remainingBalance: derived.remainingBalance,
      cashReceived: derived.nonCreditCashReceived,
      subTotal: finalSubTotal,
      lastTouched: now,
      cashierName: cashierName,
      ticketName:
          (transaction.ticketName == null || transaction.ticketName!.isEmpty)
          ? ticketName
          : transaction.ticketName,
      customerName: transaction.customerName,
      customerPhone: transaction.customerPhone,
      // Receipt / EBM fields (may be set in memory during tax receipt flow).
      receiptType: transaction.receiptType,
      sarNo: transaction.sarNo,
      receiptNumber: transaction.receiptNumber,
      totalReceiptNumber: transaction.totalReceiptNumber,
      invoiceNumber: transaction.invoiceNumber,
      receiptPrinted: transaction.receiptPrinted,
      isProformaMode: ProxyService.box.isProformaMode(),
      isTrainingMode: ProxyService.box.isTrainingMode(),
      // Caller primes the next pending below via manageTransaction. Skipping
      // updateTransaction's unawaited ensure avoids a parallel mint.
      deferEnsureNextPendingCart: true,
    );
    logSaleCompletionStage('update_transaction', txnSw.elapsedMilliseconds);
    // Keep the in-memory row aligned with what we just persisted. collectPayment
    // / applySalePaymentFieldsInMemory may have mutated cashReceived to a
    // cumulative total and remainingBalance to 0 before this mark; if those
    // stale fields leak into a later partial updateTransaction they can
    // re-park a fully-paid ticket with remainingBalance 0.
    transaction.subTotal = finalSubTotal;
    transaction.lastTouched = now;
    transaction.createdAt = now;
    transaction.status = persistedStatus;
    transaction.isLoan = derived.shouldBeLoan;
    transaction.remainingBalance = derived.remainingBalance;
    transaction.cashReceived = derived.nonCreditCashReceived;

    if (!deferPaymentPersist) {
      final paySw = Stopwatch()..start();
      await saveSalePaymentRows(
        sync: capella,
        transactionId: transaction.id,
        payments: paymentsToPersist,
        replacePriorRows: replacePriorRows,
      );
      logSaleCompletionStage('save_payments', paySw.elapsedMilliseconds);
    }

    logSaleCompletionStage(
      'mark_completed_tx',
      markSw.elapsedMilliseconds,
      extra: 'defer_payments=$deferPaymentPersist',
    );

    // Prime the next pending *during* mark (receipt / payment UI still up) so
    // after cart clear the header can flip Txn ID with no extra Capella wait.
    // Safe while old lines remain: Pay/header prefer display-owned txn ids.
    if (mounted) {
      final isExpense = ProxyService.box.isOrdering() ?? false;
      final branchId = ProxyService.box.getBranchId();
      if (branchId != null && branchId.isNotEmpty) {
        try {
          final nextPending = await capella.manageTransaction(
            transactionType: isExpense
                ? TransactionType.purchase
                : TransactionType.sale,
            isExpense: isExpense,
            branchId: branchId,
          );
          if (nextPending != null &&
              nextPending.id.isNotEmpty &&
              nextPending.id != transaction.id &&
              nextPending.status == PENDING) {
            writeCachedPendingCartTransactionWidget(
              ref,
              isExpense: isExpense,
              transaction: nextPending,
            );
            ref
                .read(optimisticCartProvider.notifier)
                .bindPendingTransaction(nextPending.id);
          }
        } catch (e, s) {
          talker.error(
            'markTransactionAsCompleted: failed to prime next pending cart: $e',
            s,
          );
        }
      }
      ref.read(pendingCartSaleSessionProvider.notifier).state =
          ref.read(pendingCartSaleSessionProvider) + 1;
    }

    return (
      wasLoan: derived.shouldBeLoan,
      isPendingReview: persistedStatus == saleCompletionStatusPendingReview,
      deferredPayments: deferPaymentPersist ? paymentsToPersist : null,
      replacesPriorPayments: replacePriorRows,
    );
  }

  /// Attached customer for checkout/receipt: prefers [attachedCustomerProvider]
  /// cache (warmed by Quick Selling / mobile checkout UI), then fetches once.
  Future<Customer?> _resolveAttachedCustomerForSale({
    required ITransaction transaction,
    Customer? hint,
    required bool fetchIfMissing,
  }) async {
    if (hint != null) return hint;

    final customerId = transaction.customerId;
    if (customerId == null || customerId.isEmpty) return null;

    final cached = ref.read(attachedCustomerProvider(customerId)).asData?.value;
    if (cached != null) return cached;

    if (!fetchIfMissing) return null;

    return ref.read(attachedCustomerProvider(customerId).future);
  }

  /// Get country calling code from country name.
  ///
  /// Reads the same worldwide table signup does, so a customer from outside the
  /// dozen countries this used to list no longer gets dialled as Rwandan.
  String _getCountryCallingCode(String? countryName) {
    // The shared table stores E.164 codes with their `+`; this caller wants the
    // bare digits.
    return signupDialCodeFor(countryName).substring(1);
  }

  Future<void> _processDigitalPayment({
    required Customer? customer,
    required ITransaction transaction,
    required double amount,
    required double discount,
    required String branchId,
    required Function completeTransaction,
    required String paymentType,
    Function? onPaymentConfirmed,
    Function(String)? onPaymentFailed,
    required List<Payment> paymentMethods,
    String? ticketName,
    required double finalSubTotal,
    String? completionCashierName,
    required List<TransactionItem> transactionItems,
    required bool allowSellingBelowStock,
    required bool isProformaOrTraining,
    required String receiptTypeForStock,
    required String stockIoSarTyCd,
    double overrideAlreadyPaid = 0.0,
  }) async {
    try {
      // customer.telNo from database already has country code (e.g., "+250783054874")
      // currentSaleCustomerPhoneNumber from localStorage is just digits (e.g., "783054874")
      String phoneNumber;
      if (customer?.telNo != null) {
        phoneNumber = customer!.telNo!.replaceAll("+", "");
      } else {
        // Get country code dynamically from business country
        final branch = await ProxyService.getStrategy(
          Strategy.capella,
        ).activeBranch(branchId: ProxyService.box.getBranchId()!);
        final business = await ProxyService.getStrategy(
          Strategy.capella,
        ).getBusiness(businessId: branch.businessId!);
        final countryCode = _getCountryCallingCode(business?.country);

        String localPhone =
            ProxyService.box.currentSaleCustomerPhoneNumber() ?? "";

        // Remove leading 0 if present (e.g., "0783054874" -> "783054874")
        if (localPhone.startsWith("0")) {
          localPhone = localPhone.substring(1);
        }

        // Only add country code prefix if phone doesn't already start with it
        phoneNumber = localPhone.startsWith(countryCode)
            ? localPhone
            : "$countryCode$localPhone";
      }

      final uuid = Uuid();
      final paymentId = uuid.v4();
      // Only the MoMo part of a split sale: the rest was paid another way.
      final amountPayable = momoRequestAmount(
        paymentLinesForSaleCompletion(paymentMethods),
        transaction.subTotal!,
      );
      final finalPrice = amountPayable.toInt();

      // The row goes in **before** the request, not after.
      //
      // Written afterwards it races the gateway: a fast settlement lands before
      // the row exists, the server finds nothing to update, and a sale that was
      // actually paid for sits at "pending" until the listener times out
      // (`data-connector/MOMO_BILLING.md` §3.6).
      await Supabase.instance.client.from('customer_payments').upsert({
        'id': paymentId,
        'phone_number': phoneNumber,
        'payment_status': "pending",
        'amount_payable': amountPayable,
        'transaction_id': transaction.id,
      });

      await _sendpaymentRequest(
        phoneNumber: phoneNumber,
        branchId: branchId,
        externalId: transaction.id,
        finalPrice: finalPrice,
        // Which row to settle. The server matches on `customerPaymentId` first
        // and `transactionId` second; sending neither left it falling back to
        // its own MoMo reference, which never matches the id the client wrote
        // here — so the update silently went nowhere.
        customerPaymentId: paymentId,
        transactionId: transaction.id,
        // Same ticket, same key: a second tap on Pay returns the request
        // already in flight instead of debiting the customer twice. Keyed on
        // the sale, not the MoMo part: editing or re-balancing a split must
        // not mint a new key and so a second live debit.
        idempotencyKey: MomoIdempotency.forTransaction(
          transaction.id,
          transaction.subTotal!.toInt(),
        ),
      );

      talker.info("📤 Payment request sent to phone: $phoneNumber");
      talker.info("💰 Amount: $finalPrice");

      talker.info(
        "⏳ Payment status set to PENDING - Waiting for user confirmation...",
      );
      talker.info(
        "🔍 Setting up realtime listener for transaction: ${transaction.id}",
      );

      talker.info(
        "👂 Realtime listener active - Will trigger when payment status = 'completed'",
      );

      // Retire the previous attempt before arming this one. Left running, its
      // timer fires against *this* attempt's channel and unsubscribes a live
      // listener (Pay tapped twice inside the 60s window), after which no
      // confirmation can ever arrive.
      final int paymentAttempt = ++_digitalPaymentAttempt;
      _paymentTimeout?.cancel();
      _paymentTimeout = null;
      await _paymentStatusSubscription?.cancel();
      _paymentStatusSubscription = null;
      final previousChannel = _paymentStatusChannel;
      _paymentStatusChannel = null;
      if (previousChannel != null) {
        // Not awaited: unsubscribe carries its own socket timeout and this is
        // the Pay hot path.
        unawaited(() async {
          try {
            await previousChannel.unsubscribe();
          } catch (e) {
            talker.warning(
              'Could not unsubscribe previous payment channel: $e',
            );
          }
        }());
      }

      // Add timeout for payment confirmation (60 seconds)
      // Store timer reference for cleanup in dispose()
      _paymentTimeout = Timer(Duration(seconds: 60), () {
        // A newer attempt owns the channel now — leave it alone.
        if (paymentAttempt != _digitalPaymentAttempt) return;
        if (_isProcessingPayment) return;

        talker.warning("⏰ Payment confirmation timeout after 60 seconds");
        _paymentStatusChannel?.unsubscribe();
        _paymentStatusChannel = null;

        // The sale is no longer in flight: release the completion lock (else
        // every later cart tap is silently dropped by [PosCartAddService]) and
        // drop the Pay spinner, which is otherwise never cleared on this path.
        _releaseDigitalSaleLock();
        if (mounted) {
          ref.read(payButtonStateProvider.notifier).stopLoading();
        }

        final timeoutMessage =
            FlipperL10n.current.cartPaymentConfirmationTimeout;
        onPaymentFailed?.call(timeoutMessage);
        // Hosts that pass no [onPaymentFailed] would otherwise show nothing at
        // all — the till just sat on a dead spinner.
        if (onPaymentFailed == null && mounted && context.mounted) {
          showCustomSnackBarUtil(
            context,
            timeoutMessage,
            backgroundColor: Colors.red,
            showCloseButton: true,
          );
        }
      });

      // Named so a cancelled receipt step can run again from Pay (see
      // [holdPaidSaleForReceipt]) with the payment that was confirmed.
      late final Future<void> Function(PostgresChangePayload) onPaymentRow;
      // Which completion steps this attempt has done. A retry from Pay skips
      // them, so a receipt is never issued twice.
      final saleProgress = MomoPaidSaleProgress();

      // Create channel with callback
      final channel = Supabase.instance.client
          .channel(
            'schema-db-changes',
            opts: const RealtimeChannelConfig(ack: true),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'customer_payments',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'transaction_id',
              value: transaction.id,
            ),
            callback: onPaymentRow = (payload) async {
              // Extract the new record from the payload
              final newRecord = payload.newRecord;
              // Filter for completed payments only
              if (newRecord['payment_status'] != 'completed') return;
              // Paid and waiting for Pay to issue the receipt: a later update
              // to the payment row must not complete the sale on its own.
              if (_paidReceiptHold.holds(transaction.id)) return;

              // Prevent double-processing
              if (_isProcessingPayment) {
                talker.warning(
                  "⚠️ Already processing payment, skipping duplicate event",
                );
                return;
              }

              // Mark as processing
              _isProcessingPayment = true;

              talker.info(
                "✅ Payment CONFIRMED by user - Status: ${newRecord['paymentStatus']}",
              );
              talker.info(
                "📱 Phone: ${newRecord['phoneNumber']}, Amount: ${newRecord['amountPayable']}",
              );

              // Check if widget is still mounted before proceeding
              if (!mounted) {
                talker.warning("Widget disposed, skipping payment completion");
                _isProcessingPayment = false;
                _paymentTimeout?.cancel();
                _releaseDigitalSaleLock();
                return;
              }

              await completePaidSale(
                transactionId: transaction.id,
                paymentAttempt: paymentAttempt,
                progress: saleProgress,
                issueReceipt: () {
                  // Call the onPaymentConfirmed callback to update UI
                  onPaymentConfirmed?.call();

                  talker.info(
                    "🧾 Starting receipt generation after payment confirmation...",
                  );
                  return _finalStepInCompletingTransaction(
                    customer: customer,
                    transaction: transaction,
                    amount: amount,
                    discount: discount,
                    paymentMethods: paymentMethods,
                    paymentType: paymentType,
                    ticketName: ticketName,
                    preloadedLineItemsForCollectPayment: transactionItems,
                    skipCollectPaymentTransactionPersist: false,
                    completeTransaction: () {
                      // For digital payments, don't call completeTransaction yet
                      // We'll call it after this succeeds
                      talker.info(
                        "✅ Receipt generation completed for digital payment",
                      );
                      talker.info("📄 Receipt successfully saved and synced");
                    },
                  );
                },
                markComplete: () => markTransactionAsCompleted(
                  transaction: transaction,
                  finalSubTotal: finalSubTotal,
                  paymentMethods: paymentMethods,
                  ticketName: ticketName,
                  cashierName: completionCashierName,
                  lineItemsForAgentCommission: transactionItems,
                  deferPaymentPersist: true,
                  overrideAlreadyPaid: overrideAlreadyPaid,
                ),
                finishSale: (mark) async {
                  final deferredPayments = mark.deferredPayments;
                  if (deferredPayments != null && deferredPayments.isNotEmpty) {
                    final capellaStrategy = ProxyService.getStrategy(
                      Strategy.capella,
                    );
                    await _persistSalePaymentLines(
                      capella: capellaStrategy,
                      transactionId: transaction.id,
                      payments: deferredPayments,
                      replacePriorRows: mark.replacesPriorPayments,
                    );
                  }

                  // Ticket Review + Handover workflow: keep parity with the cash
                  // path (`_finalStepInCompletingTransaction` above) — stock
                  // deduction (local + RRA) is deferred to the Stock Manager's
                  // handover step for a fully-paid digital-payment sale too.
                  final reviewWorkflowDefersStock =
                      ProxyService.settings.enableTicketReviewWorkflow &&
                      !mark.wasLoan;
                  if (!reviewWorkflowDefersStock) {
                    await runLocalStockDeductionThenScheduleRra(
                      transactionItems: transactionItems,
                      allowSellingBelowStock: allowSellingBelowStock,
                      isProformaOrTraining: isProformaOrTraining,
                      transactionId: transaction.id,
                      transaction: transaction,
                      receiptType: receiptTypeForStock,
                      sarTyCd: stockIoSarTyCd,
                    );
                  }
                },
                completeTransaction: completeTransaction,
                retry: () => onPaymentRow(payload),
                onPaymentFailed: onPaymentFailed,
              );
            },
          );

      // Subscribe to the channel with status monitoring
      _paymentStatusChannel = channel.subscribe();
    } catch (e) {
      talker.error("Error in digital payment processing: $e");
      rethrow;
    }
  }

  /// Ends a digital sale attempt that will not complete: grid taps work
  /// again (see [PosCartAddService]) and a new Pay can start.
  void _releaseDigitalSaleLock() {
    ProxyService.box.writeBool(key: 'transactionCompleting', value: false);
    ProxyService.box.writeBool(key: 'transactionInProgress', value: false);
  }

  /// MoMo confirmed the payment but the sale did not complete: the receipt
  /// step was cancelled or failed, or the receipt was issued
  /// ([receiptIssued]) but the sale could not be saved.
  ///
  /// The wait for the payment ends: the timer stops and the listener is
  /// unsubscribed, so a later update to the payment row cannot complete the
  /// sale. The sale itself stays open and paid. The completion lock stays
  /// set, so grid taps cannot change what was paid for, and the next Pay on
  /// this ticket runs [issueReceipt] instead of charging again.
  @visibleForTesting
  void holdPaidSaleForReceipt({
    required String transactionId,
    required int paymentAttempt,
    required Future<void> Function() issueReceipt,
    bool receiptIssued = false,
  }) {
    // Only retire the timer and listener if they still belong to this attempt.
    if (paymentAttempt == _digitalPaymentAttempt) {
      _paymentTimeout?.cancel();
      _paymentTimeout = null;
      _paymentStatusChannel?.unsubscribe();
      _paymentStatusChannel = null;
    }
    if (!mounted) {
      // Nothing is left to press Pay on: end the attempt as the disposed
      // path does.
      _releaseDigitalSaleLock();
      return;
    }
    _paidReceiptHold.hold(
      transactionId: transactionId,
      issueReceipt: issueReceipt,
    );
    ref.read(payButtonStateProvider.notifier).stopLoading();
    showCustomSnackBarUtil(
      context,
      receiptIssued
          ? FlipperL10n.current.cartPaymentReceivedSaleNotSaved
          : FlipperL10n.current.cartPaymentReceivedReceiptPending,
      backgroundColor: Colors.orange,
      duration: const Duration(seconds: 10),
      showCloseButton: true,
    );
  }

  /// Completion failed after MoMo confirmed the payment.
  ///
  /// Once the sale is recorded as complete, only follow-up work failed: the
  /// sale is no longer in flight, so the lock is released (left set, every
  /// later cart tap is a silent no-op). Before that, the customer has paid
  /// and the sale is not saved, so it is held exactly as a cancelled purchase
  /// code is, and the next Pay runs [retryReceipt], which skips the steps in
  /// [progress] that already succeeded. A retry from Pay that fails is held
  /// again rather than lost.
  @visibleForTesting
  void endPaidSaleAfterError({
    required String transactionId,
    required int paymentAttempt,
    required MomoPaidSaleProgress progress,
    required Future<void> Function() retryReceipt,
  }) {
    if (progress.saleMarkedComplete) {
      ProxyService.box.writeBool(key: 'transactionCompleting', value: false);
      return;
    }
    holdPaidSaleForReceipt(
      transactionId: transactionId,
      paymentAttempt: paymentAttempt,
      issueReceipt: retryReceipt,
      receiptIssued: progress.receiptIssued,
    );
  }

  /// Completes a MoMo sale once the payment is confirmed: the receipt, then
  /// the sale is recorded as complete, then [finishSale] (payment rows,
  /// stock) and the host's [completeTransaction].
  ///
  /// [progress] lasts as long as the payment attempt, and [retry] (what Pay
  /// runs for a held sale) comes back here with it. Steps that already
  /// succeeded are skipped, so an issued receipt, a fiscal document, is never
  /// issued a second time.
  @visibleForTesting
  Future<void> completePaidSale<M>({
    required String transactionId,
    required int paymentAttempt,
    required MomoPaidSaleProgress progress,
    required Future<bool> Function() issueReceipt,
    required Future<M> Function() markComplete,
    required Future<void> Function(M mark) finishSale,
    required Function completeTransaction,
    required Future<void> Function() retry,
    Function(String)? onPaymentFailed,
  }) async {
    try {
      if (!progress.receiptIssued) {
        if (!await issueReceipt()) {
          // User cancelled or receipt generation did not complete.
          talker.info(
            "ℹ️ Receipt generation did not complete; not closing bottom sheet",
          );
          _isProcessingPayment = false;
          // The customer has paid, so this is not a cancelled sale.
          // The cart stays locked and Pay issues the receipt.
          holdPaidSaleForReceipt(
            transactionId: transactionId,
            paymentAttempt: paymentAttempt,
            issueReceipt: retry,
          );
          return;
        }
        progress.receiptIssued = true;
      }

      // Digital payment confirmed and receipt generated successfully
      // NOW we can call the actual completeTransaction callback
      talker.info(
        "✅ Digital payment completed successfully - Closing bottom sheet",
      );
      final mark = await markComplete();
      progress.saleMarkedComplete = true;
      await finishSale(mark);

      _isProcessingPayment = false;
      _paymentTimeout?.cancel(); // Cancel timeout on success

      _clearSaleCustomerContextAfterSale();
      // Await cart clear so taps cannot land on the paid ticket while
      // the old lines are still visible (same race as cash path).
      try {
        await _invokeCompleteTransactionCallback(completeTransaction);
      } catch (e) {
        talker.error("Error in completeTransaction callback: $e");
      }
      _resetDigitalReceiptToggleAfterSale();

      talker.info(
        "✅ completeTransaction callback executed - Bottom sheet should now close",
      );
    } catch (e) {
      talker.error("❌ Error completing transaction after payment: $e");
      _isProcessingPayment = false; // Reset flag on error
      _paymentTimeout?.cancel(); // Cancel timeout on error
      endPaidSaleAfterError(
        transactionId: transactionId,
        paymentAttempt: paymentAttempt,
        progress: progress,
        retryReceipt: retry,
      );
      onPaymentFailed?.call(e.toString().replaceAll('Exception: ', ''));
      rethrow;
    }
  }

  /// Runs the held receipt step when [transactionId] is a paid MoMo ticket.
  /// Returns false when it is not.
  bool _resumePaidSaleReceipt(String transactionId) => _paidReceiptHold.resume(
    transactionId,
    onError: (Object e, StackTrace s) =>
        talker.error('Issuing the receipt for a paid sale failed: $e', s),
  );

  Future<bool> _finalStepInCompletingTransaction({
    required Customer? customer,
    required ITransaction transaction,
    required double amount,
    required double discount,
    required String paymentType,
    required Function completeTransaction,
    required List<Payment> paymentMethods,
    String? ticketName,
    List<TransactionItem>? preloadedLineItemsForCollectPayment,

    /// When true, [collectPayment] skips persisting the txn row because [completeTransaction]
    /// immediately calls [markTransactionAsCompleted] (sync cash path). When false, persist
    /// in [collectPayment] so a later early return (e.g. receipt cancelled) still records payment.
    bool skipCollectPaymentTransactionPersist = false,
  }) async {
    try {
      // Check if widget is still mounted before using ref
      if (!mounted) {
        talker.warning("Widget disposed, cannot complete transaction");
        return false;
      }

      // A CREDIT line is not money in the drawer: it parks the sale as a loan,
      // and [finalizePayment] must not read it as payment received.
      final creditTenderAmount = sumCreditTenderFromPaymentMethods(
        paymentMethods,
      );

      // Prefer live customer TIN over a stale denormalized ticket field so
      // clearing TIN on the customer no longer forces a purchase-code dialog.
      Customer? liveCustomer = customer;
      if (transaction.customerId != null &&
          transaction.customerId!.isNotEmpty) {
        try {
          final fetched = (await ProxyService.getStrategy(
            Strategy.capella,
          ).customers(id: transaction.customerId)).firstOrNull;
          if (fetched != null) liveCustomer = fetched;
        } catch (_) {}
      }

      var effectiveTin = liveCustomer != null
          ? (liveCustomer.custTin?.trim() ?? '')
          : (transaction.customerTin?.trim() ?? '');
      if (effectiveTin != (transaction.customerTin?.trim() ?? '')) {
        transaction.customerTin = effectiveTin.isEmpty ? null : effectiveTin;
      }

      // A purchase code only exists to attach a buyer's RRA order code to a
      // signed EBM receipt. [finalizePayment] drops [purchaseCode] on the floor
      // whenever EBM will not sign (non-VAT business, no tax server, tax
      // service stopped) — see [addFieldIfCondition], which also needs a
      // non-null purchaseCode before it writes custTin/prcOrdCd. So a non-VAT
      // business must never see this dialog: it demands a code they do not have
      // (the field is `required`) and Cancel aborts the whole sale.
      // A branch whose `ebms.purchase_code_required` is off (server-owned)
      // sells to a TIN without the code: RWTax puts the TIN only in
      // `receipt.custTin`.
      // A phone saved as the TIN (older customers) is no TIN: never ask.
      // Both phones, as RWTax.addFieldIfCondition checks them, so a TIN this
      // skips is never sent to RRA either.
      final buyerTin = rraBuyerTin(
        effectiveTin,
        phone: liveCustomer?.telNo,
        otherPhone: transaction.customerPhone,
      );
      final needsPurchaseCode =
          buyerTin != null &&
          await ebmWillSignReceipt() &&
          await branchRequiresPurchaseCode();

      if (needsPurchaseCode) {
        // Show dialog and capture whether the dialog completed successfully
        final bool? dialogResult =
            await additionalInformationIsRequiredToCompleteTransaction(
              amount: amount,
              onComplete: completeTransaction,
              discount: discount,
              paymentType: paymentTypeController.text,
              transaction: transaction,
              context: context,
              customer: liveCustomer,
              creditTenderAmount: creditTenderAmount,
            );

        // If user cancelled or dialog didn't complete, propagate false
        if (dialogResult != true) {
          if (mounted) {
            // Stop loading but DO NOT refresh the pendingTransaction stream here.
            // Capella ensures the next pending cart when status leaves [PENDING];
            // refreshing here can cancel the Ditto observer and is unnecessary.
            ref.read(payButtonStateProvider.notifier).stopLoading();
          }
          return false;
        }

        if (mounted) {
          ref.read(payButtonStateProvider.notifier).stopLoading();
        }
      } else {
        // Get the controller value before async operations
        final customerNameController = mounted
            ? ref.watch(customerNameControllerProvider)
            : TextEditingController();

        final sendDigitalReceipt = await resolveSendDigitalReceipt(
          transaction.id,
        );

        await finalizePayment(
          formKey: formKey,
          countryCodeController: countryCodeController,
          customerNameController: customerNameController,
          context: context,
          paymentType: paymentType,
          transactionType: TransactionType.sale,
          transaction: transaction,
          amount: amount,
          onComplete: completeTransaction,
          discount: discount,
          preloadedLineItemsForCollectPayment:
              preloadedLineItemsForCollectPayment,
          skipTransactionPersist: skipCollectPaymentTransactionPersist,
          deferPersistTaxReceiptFields: true,
          sendDigitalReceipt: sendDigitalReceipt,
          customer: liveCustomer,
          creditTenderAmount: creditTenderAmount,
          onSuccess: () {
            ref.read(payButtonStateProvider.notifier).stopLoading();
          },
        );

        if (mounted) {
          ref.read(payButtonStateProvider.notifier).stopLoading();
        }
      }

      return true;
    } catch (e) {
      rethrow;
    }
  }

  /// a method to send payment request
  Future<bool> _sendpaymentRequest({
    required String phoneNumber,
    required int finalPrice,
    required String branchId,
    required String externalId,
    required String idempotencyKey,
    String? customerPaymentId,
    String? transactionId,
  }) async {
    try {
      final response = await ProxyService.ht.makePayment(
        payeemessage: "Pay for Goods",
        payerMessage: "Pay for Goods",
        paymentType: "PaymentNormal",
        externalId: externalId,
        phoneNumber: phoneNumber.replaceAll("+", ""),
        branchId: branchId,
        amount: finalPrice,
        flipperHttpClient: ProxyService.http,
        idempotencyKey: idempotencyKey,
        customerPaymentId: customerPaymentId,
        transactionId: transactionId,
      );
      return response;
    } catch (e) {
      rethrow;
    }
  }

  // Helper method to handle payment errors
  void _handlePaymentError(
    dynamic error,
    StackTrace stackTrace,
    BuildContext context,
  ) {
    String errorMessage;

    if ((ProxyService.box.enableDebug() ?? false)) {
      // In debug mode, show the stack trace
      errorMessage = stackTrace.toString().split('Caught Exception: ').last;
    } else {
      // In production mode, show a user-friendly error message
      errorMessage = error.toString();
      if (error is Exception) {
        errorMessage = error.toString().split('Exception: ').last;
      }
      errorMessage = errorMessage.toString().split('Caught Exception: ').last;
    }

    // Use the standardized snackbar utility
    showCustomSnackBarUtil(
      context,
      errorMessage,
      backgroundColor: Colors.red[600],
    );
  }

  Future<bool?> additionalInformationIsRequiredToCompleteTransaction({
    required String paymentType,
    required double amount,
    required ITransaction transaction,
    required double discount,
    required Function onComplete,
    required BuildContext context,
    Customer? customer,
    double creditTenderAmount = 0.0,
  }) async {
    if (transaction.customerTin != null &&
        transaction.customerTin!.isNotEmpty) {
      final result = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          final double height = MediaQuery.of(dialogContext).size.height;
          final double adjustedHeight = height * 0.8;

          final sendDigitalReceiptFuture = resolveSendDigitalReceipt(
            transaction.id,
          );

          return BlocProvider(
            create: (context) => PurchaseCodeFormBloc(
              formKey: formKey,
              countryCodeController: countryCodeController,
              onComplete: onComplete,
              customerNameController: ref.watch(customerNameControllerProvider),
              amount: amount,
              discount: discount,
              paymentType: paymentType,
              transaction: transaction,
              context: dialogContext,
              skipTransactionPersist: true,
              sendDigitalReceiptFuture: sendDigitalReceiptFuture,
              customer: customer,
              creditTenderAmount: creditTenderAmount,
            ),
            child: Builder(
              builder: (context) {
                final formBloc = context.read<PurchaseCodeFormBloc>();

                return AlertDialog(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  backgroundColor: Colors.grey[100],
                  title: Text(
                    dialogContext.flipperL10n.digitalReceipt,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.blue[800],
                    ),
                    textAlign: TextAlign.center,
                  ),
                  content: SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: adjustedHeight),
                      child: Padding(
                        padding: const EdgeInsets.all(16.0),
                        child: FormBlocListener<PurchaseCodeFormBloc, String, String>(
                          onSubmitting: (context, state) {
                            ref
                                .read(isProcessingProvider.notifier)
                                .toggleProcessing();
                          },
                          onSuccess: (context, state) {
                            ref
                                .read(isProcessingProvider.notifier)
                                .stopProcessing();

                            unawaited(
                              DigitalReceiptService.queueSmsAfterReceiptUpload(
                                transaction.id,
                              ),
                            );

                            // Do NOT call onComplete() here: finalizePayment (run
                            // from the bloc's onSubmitting) already invoked it on
                            // RRA success, which marks the transaction complete and
                            // clears the cart. Calling it again double-completes the
                            // sale (double markTransactionAsCompleted / stream
                            // invalidation). Just close the dialog.
                            Navigator.of(dialogContext).pop(true);
                          },
                          onFailure: (context, state) {
                            ref
                                .read(isProcessingProvider.notifier)
                                .stopProcessing();
                          },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Text(
                                dialogContext.flipperL10n.needDigitalReceipt,
                                style: TextStyle(
                                  fontSize: 18,
                                  color: Colors.grey[800],
                                ),
                                textAlign: TextAlign.center,
                              ),
                              SizedBox(height: 24),
                              TextFieldBlocBuilder(
                                textFieldBloc: formBloc.purchaseCode,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  labelText:
                                      dialogContext.flipperL10n.purchaseCode,
                                  fillColor: Colors.white,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide.none,
                                  ),
                                  prefixIcon: Icon(
                                    Icons.receipt,
                                    color: Colors.blue[800],
                                  ),
                                  // Explicit error styling to ensure validation
                                  // errors render visibly (red) across themes
                                  errorStyle: TextStyle(color: Colors.red[700]),
                                  errorBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(
                                      color: Colors.red.shade700,
                                      width: 1.5,
                                    ),
                                  ),
                                  focusedErrorBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(
                                      color: Colors.red.shade700,
                                      width: 2.0,
                                    ),
                                  ),
                                ),
                                onSubmitted: (value) {
                                  talker.warning("purchase code submitted[1]");
                                  formBloc.submit();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  actions: <Widget>[
                    BlocBuilder<PurchaseCodeFormBloc, FormBlocState>(
                      builder: (context, state) {
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop(false),
                              child: Text(dialogContext.flipperL10n.cancel),
                            ),
                            SizedBox(width: 8),
                            FlipperButton(
                              busy: state is FormBlocSubmitting,
                              text: dialogContext.flipperL10n.submit,
                              textColor: Colors.black,
                              onPressed: () => formBloc.submit(),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                );
              },
            ),
          );
        },
      );

      return result;
    }
    return null;
  }

  void handleTicketNavigation(ITransaction transaction) {
    final _routerService = locator<RouterService>();
    _routerService.navigateTo(TicketsListRoute(transaction: transaction));
  }

  String getCartItemCount({required String transactionId}) {
    return ref
            .watch(transactionItemsProvider(transactionId: transactionId))
            .value
            ?.length
            .toString() ??
        '0';
  }

  double getSumOfItems({String? transactionId}) {
    final items = ref.watch(posCartDisplayItemsProvider);
    if (items.isEmpty && transactionId != null) {
      final transactionItems = ref.watch(
        transactionItemsProvider(transactionId: transactionId),
      );
      if (transactionItems.hasValue) {
        return _sumTransactionItems(transactionItems.value!);
      }
      return 0.0;
    }
    return _sumTransactionItems(items);
  }

  double _sumTransactionItems(List<TransactionItem> items) {
    final settingsService = locator<SettingsService>();
    final isCurrencyDecimal = settingsService.isCurrencyDecimal;

    return items.fold(0.0, (sum, item) {
      final val = (item.price * item.qty).toDouble();
      return sum +
          (isCurrencyDecimal
              ? val.roundToTwoDecimalPlaces()
              : val.roundToDouble());
    });
  }
}
