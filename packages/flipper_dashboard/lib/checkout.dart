// ignore_for_file: unused_result

import 'dart:async';
import 'dart:math' as math;

import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/CheckoutProductView.dart';
import 'package:flipper_dashboard/mixins/previewCart.dart';
import 'package:flipper_dashboard/mixins/transaction_computation_mixin.dart';
import 'package:flipper_dashboard/refresh.dart';
import 'package:flipper_dashboard/controllers/checkout_controller.dart';
import 'package:flipper_dashboard/widgets/checkout_error_recovery_screen.dart';
import 'package:flipper_dashboard/widgets/pos_default_view.dart';
import 'package:flipper_dashboard/widgets/pos_shift_gate.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_dashboard/QuickSellingView.dart';
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flipper_dashboard/functions.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart'
    as oldImplementationOfRiverpod;
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:stacked/stacked.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_services/navigation_guard_service.dart';
import 'package:flipper_models/providers/cached_pending_cart_transaction_provider.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/pay_button_provider.dart';
import 'package:flipper_dashboard/providers/customer_provider.dart';
import 'package:flipper_dashboard/utils/customer_pay_gate.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_ui/flipper_ui.dart';

/// Customer search now lives inside [QuickSellingView] (cart column). No top
/// overlay inset on desktop checkout.
const double _kDesktopCheckoutBodyTopInset = 0.0;

/// Orders status filter. [inTransit] and [fulfilled] are the two-step
/// transfer states (sent, not yet received / everything received).
enum OrderStatus { pending, approved, inTransit, fulfilled }

class CheckOut extends StatefulHookConsumerWidget {
  const CheckOut({Key? key, this.isBigScreen = false}) : super(key: key);

  /// When omitted (e.g. web URL `/check-out`), layout follows viewport width.
  final bool isBigScreen;

  @override
  CheckOutState createState() => CheckOutState();
}

class CheckOutState extends ConsumerState<CheckOut>
    with
        TickerProviderStateMixin,
        WidgetsBindingObserver,
        TextEditingControllersMixin,
        TransactionMixinOld,
        PreviewCartMixin,
        TransactionComputationMixin,
        Refresh {
  TabController? tabController;
  bool _attachCartReconciliation = false;
  bool _mobileFirstFrameReady = false;

  @override
  void initState() {
    super.initState();
    NavigationGuardService().startCriticalWorkflow();

    if (mounted) {
      WidgetsBinding.instance.addObserver(this);
      if (widget.isBigScreen) {
        tabController = TabController(length: 3, vsync: this);
        _attachCartReconciliation = true;
      } else {
        // [CheckoutProductView] requires a controller; mobile UI does not use tabs.
        tabController = TabController(length: 1, vsync: this);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _mobileFirstFrameReady = true;
            _attachCartReconciliation = true;
          });
        });
      }
    }

    if (widget.isBigScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _warmPendingCartAfterOpen();
      });
    }
  }

  void _warmPendingCartAfterOpen() {
    syncPosCartIsExpenseWidget(ref);
    warmPosCartPendingTransactionCacheWidget(ref, isExpense: false);
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) return;
    unawaited(
      ProxyService.getStrategy(Strategy.capella)
          .pendingTransactionFuture(
            branchId: branchId,
            transactionType: TransactionType.sale,
            isExpense: false,
          )
          .then((txn) {
            scheduleWriteCachedPendingCartTransactionWidget(
              ref,
              isExpense: false,
              transaction: txn,
            );
          }),
    );
  }

  @override
  void dispose() {
    NavigationGuardService().endCriticalWorkflow();
    WidgetsBinding.instance.removeObserver(this);
    tabController?.dispose();
    discountController.dispose();
    receivedAmountController.dispose();
    customerPhoneNumberController.dispose();
    paymentTypeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      child: PosShiftGate(child: _buildMainContent()),
    );
  }

  Widget _buildMainContent() {
    if (!widget.isBigScreen && !_mobileFirstFrameReady) {
      return _buildMobileOpeningFrame();
    }

    if (_attachCartReconciliation) {
      ref.listen(posCartStreamReconciliationProvider, (_, __) {});
    }

    // Mobile POS: [CheckoutProductView] owns pending-txn + catalog streams; skip
    // an extra outer [when] so the route paints on the first frame.
    if (!widget.isBigScreen) {
      return _buildDataWidget(
        readCachedPendingCartTransactionWidget(ref, isExpense: false),
      );
    }

    // [_warmPendingCartAfterOpen] may resolve the pending cart before the Ditto
    // stream emits; watching the cache avoids a stuck "Preparing checkout…" footer.
    listenCachedPendingCartTransactionSyncWidget(ref, isExpense: false);

    final cachedTransaction = ref.watch(cachedPendingSaleTransactionProvider);
    final transactionAsyncValue = ref.watch(
      pendingTransactionStreamProvider(isExpense: false),
    );
    final transaction = transactionAsyncValue.value ?? cachedTransaction;

    if (transactionAsyncValue.hasError && transaction == null) {
      return CheckoutErrorRecoveryScreen(
        error: transactionAsyncValue.error!,
        isExpense: false,
        onRecovered: () async {
          ref.refresh(pendingTransactionStreamProvider(isExpense: false));
        },
        onClose: () {
          if (!mounted) return;
          onWillPop(
            context: context,
            navigationPurpose: NavigationPurpose.home,
            message: context.flipperL10n.goHomeQuestion,
          );
        },
      );
    }

    return _buildDataWidget(transaction);
  }

  Widget _buildMobileOpeningFrame() {
    return const Scaffold(
      backgroundColor: Color(0xFFF4F6FB),
      body: SafeArea(
        child: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        ),
      ),
    );
  }

  Widget _buildDataWidget(ITransaction? transaction) {
    final showCart = ref.watch(oldImplementationOfRiverpod.previewingCart);
    return LayoutBuilder(
      builder: (context, constraints) {
        final useDesktopLayout =
            widget.isBigScreen ||
            constraints.maxWidth >= PosLayoutBreakpoints.mobileLayoutMaxWidth;
        return useDesktopLayout
            ? _buildBigScreenLayout(transaction)
            : _buildSmallScreenLayout(showCart: showCart);
      },
    );
  }

  Widget _buildBigScreenLayout(ITransaction? transaction) {
    // [previewingCart] must not drop [PosDefaultView]: Collect used to set
    // previewingCart then auto-back from tickets, which rendered bare
    // [QuickSellingView] and hid Tickets/Pay. Manual close left previewingCart
    // false, so Pay stayed — that mismatch is the bug.
    return ViewModelBuilder<CoreViewModel>.reactive(
      viewModelBuilder: () => CoreViewModel(),
      builder: (context, model, child) {
        return _buildBigScreenContent(transaction, model);
      },
    );
  }

  /// Prefer the till ticket being collected over the operator's pending cart
  /// so [PosDefaultView]'s Pay bar is wired to the same txn as the cart UI.
  ITransaction? _activeCheckoutTransaction(ITransaction? pending) {
    final settling = ref.watch(effectiveSettlingTillTicketProvider);
    if (settling != null && settling.transactionId.isNotEmpty) {
      // Snapshot fallback, like QuickSellingView: while the row provider is
      // still loading, falling through would bind the Pay bar to the
      // collector's own (usually empty) pending cart instead of the ticket.
      // Identity is all this needs — completion re-reads the row by id.
      final ticket =
          ref.watch(transactionByIdProvider(settling.transactionId)).value ??
          settling.ticketSnapshot;
      if (ticket != null) return ticket;
    }
    return _cartDisplayOwnerTransaction(pending, listen: true) ?? pending;
  }

  /// Non-credit money already collected for [transaction] before this tender.
  ///
  /// Mirrors `QuickSellingView._effectiveAlreadyPaid` and
  /// `MobileCheckoutScreen._effectiveAlreadyPaid`. Both of those surfaces pass
  /// their result as `overrideAlreadyPaid`; the desktop Pay bar passed nothing,
  /// so a resumed loan's earlier installment could only be recovered from the
  /// `isLoan` + [ITransaction.cashReceived] fallback inside
  /// [markTransactionAsCompleted]. When `cashReceived` disagrees with the
  /// persisted payment records (the deferred, fire-and-forget
  /// `_persistSalePaymentLines` write), prior paid resolved to 0 and
  /// [deriveSaleCompletionState] re-parked a ticket the cashier had just paid
  /// off — e.g. 600 total, 200 already paid, 400 tendered, still parked owing.
  ///
  /// Floors the fetched value with `cashReceived` on a loan so a lagging fetch
  /// can only ever *increase* prior paid, never lose an installment.
  Future<double> _priorPaidForCompletion(ITransaction transaction) async {
    final fetched = await fetchNonCreditPaid(transaction.id);
    final loanFloor = transaction.isLoan == true
        ? (transaction.cashReceived ?? 0.0)
        : 0.0;
    return math.max(fetched, loanFloor);
  }

  /// Action-path variant (Pay / ticket navigation): logs the redirect once per
  /// tap instead of on every rebuild.
  ITransaction? _resolveActiveCheckoutTransaction(ITransaction? pending) {
    final settling = ref.read(effectiveSettlingTillTicketProvider);
    if (settling != null && settling.transactionId.isNotEmpty) {
      final ticket =
          ref.read(transactionByIdProvider(settling.transactionId)).value ??
          settling.ticketSnapshot;
      if (ticket != null) return ticket;
    }
    final owner = _cartDisplayOwnerTransaction(
      pending,
      listen: false,
      logRedirect: true,
    );
    return owner ?? pending;
  }

  /// The transaction that owns every line currently on the cart, when that is
  /// **not** [pending].
  ///
  /// [posCartPendingTransactionIdProvider] resolves
  /// [pinnedPosCartTransactionIdProvider] before the pending-cart cache/stream,
  /// so a resumed ticket whose settling session was already cleared keeps
  /// rendering its own lines while `pending` is an unrelated (usually empty)
  /// pending cart. Paying `pending` in that state cannot succeed — the
  /// persisted-cart poll never converges and completion aborts with
  /// "cart not fully persisted txn=<pending> … displayTxnIds={<pinned>}".
  /// Returns null unless there is exactly one owner and it is still payable, so
  /// the normal path (cart lines belong to `pending`) is unaffected.
  ITransaction? _cartDisplayOwnerTransaction(
    ITransaction? pending, {
    required bool listen,
    bool logRedirect = false,
  }) {
    final ownerIds = ref
        .read(posCartDisplayItemsProvider)
        .map((i) => i.transactionId)
        .whereType<String>()
        .where(
          (id) => id.isNotEmpty && !OptimisticCartBootstrap.isBootstrap(id),
        )
        .toSet();
    if (ownerIds.length != 1) return null;
    final ownerId = ownerIds.single;
    if (ownerId == pending?.id) return null;
    final async = listen
        ? ref.watch(transactionByIdProvider(ownerId))
        : ref.read(transactionByIdProvider(ownerId));
    final owner = async.value;
    if (owner == null || owner.id.isEmpty) return null;
    final status = owner.status?.toLowerCase();
    if (status != PENDING.toLowerCase() && status != PARKED.toLowerCase()) {
      return null;
    }
    if (logRedirect) {
      talker.warning(
        'Checkout target redirected to the transaction that owns the cart '
        'lines: pending=${pending?.id} → owner=$ownerId '
        '(status=${owner.status}). A cart pin outlived its settling session.',
      );
    }
    return owner;
  }

  Widget _buildBigScreenContent(
    ITransaction? transaction,
    CoreViewModel model,
  ) {
    final activeTransaction = _activeCheckoutTransaction(transaction);
    return LayoutBuilder(
      builder: (context, constraints) {
        return SizedBox(
          width: constraints.maxWidth,
          height: math.max(
            0.0,
            constraints.maxHeight - _kDesktopCheckoutBodyTopInset,
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: _kDesktopCheckoutBodyTopInset),
            child: PosDefaultView(
              transaction: activeTransaction,
              quickSellingView: _buildQuickSellingView(),
              onCompleteTransaction:
                  (
                    immediateCompletion, [
                    onPaymentConfirmed,
                    onPaymentFailed,
                  ]) async {
                    // Re-resolve at tap time — settling ticket may load after
                    // the first frame that built this callback.
                    final txn = _resolveActiveCheckoutTransaction(transaction);
                    if (txn == null) {
                      return false;
                    }
                    // Desktop Pay bar lives here (not QuickSellingView's), so
                    // enforce the customer gate before any completion side
                    // effect — the collapsible capture panel otherwise lets the
                    // field validators be skipped entirely.
                    if (!_ensureCustomerBeforePay(txn)) {
                      return false;
                    }
                    // Pass the real prior-paid: a resumed loan/layaway's earlier
                    // installments must count towards the sale total, or paying
                    // off the remainder re-parks the ticket still owing.
                    final overrideAlreadyPaid = await _priorPaidForCompletion(
                      txn,
                    );
                    return await _handleCompleteTransaction(
                      txn,
                      immediateCompletion,
                      onPaymentConfirmed,
                      onPaymentFailed,
                      overrideAlreadyPaid,
                    );
                  },
              onTicketNavigation: () {
                final txn = _resolveActiveCheckoutTransaction(transaction);
                if (txn != null) {
                  handleTicketNavigation(txn);
                }
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildQuickSellingView() {
    return QuickSellingView(
      deliveryNoteCotroller: deliveryNoteCotroller,
      formKey: formKey,
      countryCodeController: countryCodeController,
      discountController: discountController,
      receivedAmountController: receivedAmountController,
      customerPhoneNumberController: customerPhoneNumberController,
      paymentTypeController: paymentTypeController,
    );
  }

  String getCartText({required String transactionId}) {
    final count = ref.watch(
      posCartDisplayItemsProvider.select(
        (items) =>
            posCartDisplayItemsForTransaction(items, transactionId).length,
      ),
    );
    return count > 0
        ? context.flipperL10n.previewCartWithCount(count)
        : context.flipperL10n.previewCart;
  }

  Future<void> _resetCheckoutAfterSuccessfulSale(
    ITransaction transaction,
  ) async {
    ProxyService.box.writeBool(key: 'transactionInProgress', value: false);
    ProxyService.box.writeBool(key: 'transactionCompleting', value: false);

    // Everything below touches `ref`; bail if the checkout was torn down during
    // the (awaited) completion so `ref` is never used after disposal. The box
    // flag resets above are lifecycle-independent and must always run.
    if (!mounted) return;

    // Capture the settling ticket before clearing so we can also unwind the
    // resume pin/cache below.
    final settling = ref.read(effectiveSettlingTillTicketProvider);
    // End any till-settling session so the operator's next cart is no longer
    // scoped to the collected ticket (posCartDisplayItemsProvider keys off it).
    ref.read(settlingTillTicketProvider.notifier).state = null;

    final branchId = ProxyService.box.getBranchId() ?? '0';

    // A collected ticket was resumed by PINNING the cart to it and caching it
    // (primePosCartForTransactionWidget). Clearing only settlingTillTicketProvider
    // leaves posCartDisplayItemsProvider still resolving the cart via that
    // pin/cache, so the ticket's now-completed lines linger instead of clearing.
    // Drop the pin + cache and suppress the ticket id so the cart empties this
    // frame — exactly like a normal sale does with its own id.
    if (settling != null && settling.transactionId.isNotEmpty) {
      ref.read(suppressedCartTransactionIdProvider.notifier).state =
          settling.transactionId;
      clearPinnedPosCartTransactionWidget(ref);
      clearCachedPendingCartTransactionWidget(
        ref,
        isExpense: ProxyService.box.isOrdering() ?? false,
      );
      final settleBranch =
          (settling.branchId != null && settling.branchId!.isNotEmpty)
          ? settling.branchId!
          : branchId;
      ref.invalidate(
        transactionItemsStreamProvider(
          transactionId: settling.transactionId,
          branchId: settleBranch,
        ),
      );
    }

    // Same pin problem outside a settling session: a plain resumed ticket is
    // pinned by _resumeOrder, nothing here unwinds it, and the pin outranks the
    // fresh pending cart newTransaction() mints below — so the completed sale's
    // lines keep resolving as the cart until the app restarts.
    clearPinnedPosCartTransactionIfWidget(ref, transactionId: transaction.id);

    ref.invalidate(
      transactionItemsStreamProvider(
        transactionId: transaction.id,
        branchId: branchId,
      ),
    );
    ref.invalidate(oldImplementationOfRiverpod.paymentMethodsProvider);

    discountController.clear();
    receivedAmountController.clear();
    customerPhoneNumberController.clear();
    deliveryNoteCotroller.clear();
    ref.read(customerNameControllerProvider).clear();

    await newTransaction(
      typeOfThisTransactionIsExpense: ProxyService.box.isOrdering() ?? false,
    );

    ref.invalidate(
      pendingTransactionStreamProvider(
        isExpense: ProxyService.box.isOrdering() ?? false,
      ),
    );

    if (ref.read(oldImplementationOfRiverpod.previewingCart)) {
      ref.read(oldImplementationOfRiverpod.previewingCart.notifier).state =
          false;
    }
  }

  /// Customer gate for the desktop/tablet Pay bar.
  ///
  /// The big-screen [PosDefaultView] and small-screen [CheckoutProductView]
  /// render their own Pay button wired to this handler (not QuickSellingView's
  /// pay bar), so the customer field validators — which only run when the
  /// collapsible capture panel is expanded — can be bypassed entirely. Uses
  /// [missingCustomerDetailsForPay] on the settling ticket or the operator
  /// transaction.
  String? _missingCustomerForPay(ITransaction transaction) {
    // While settling a queued till ticket, completion targets that ticket (see
    // startCompleteTransactionFlow), not the operator's own pending cart passed
    // here. Validate the ticket's customer; if its row has not resolved yet,
    // defer to the flow rather than risk a false block.
    final settling = ref.read(effectiveSettlingTillTicketProvider);
    final ITransaction target;
    if (settling != null && settling.transactionId.isNotEmpty) {
      final ticket = ref
          .read(transactionByIdProvider(settling.transactionId))
          .value;
      if (ticket == null) return null;
      target = ticket;
    } else {
      target = transaction;
    }

    final customerId = target.customerId;
    final attached = (customerId == null || customerId.isEmpty)
        ? null
        : ref
              .read(
                oldImplementationOfRiverpod.attachedCustomerProvider(
                  customerId,
                ),
              )
              .asData
              ?.value;

    return missingCustomerDetailsForPay(
      transaction: target,
      attachedCustomer: attached,
      typedName: ref.read(customerNameControllerProvider).text,
      typedPhone: customerPhoneNumberController.text,
      pleaseEnterCustomerName: context.flipperL10n.pleaseEnterCustomerName,
      phoneRequiredWhenTinMissing:
          context.flipperL10n.phoneRequiredWhenTinMissing,
    );
  }

  /// Runs [_missingCustomerForPay] and, when a detail is missing, stops the pay
  /// spinner and surfaces the reason. Returns true when the sale may proceed.
  ///
  /// [PreviewSaleButton] starts the spinner then delegates to the completion
  /// path and expects it to stop the spinner, so we stop it on early return.
  bool _ensureCustomerBeforePay(ITransaction transaction) {
    final missingCustomer = _missingCustomerForPay(transaction);
    if (missingCustomer == null) return true;
    ref.read(payButtonStateProvider.notifier).stopLoading();
    if (mounted) showErrorNotification(context, missingCustomer);
    return false;
  }

  Future<bool> _handleCompleteTransaction(
    ITransaction transaction,
    bool immediateCompletion, [
    Function? onPaymentConfirmed,
    Function(String)? onPaymentFailed,
    double overrideAlreadyPaid = 0.0,
    bool showSuccessSnackBar = true,
  ]) async {
    final controller = CheckoutController(ref: ref, context: context);

    final transactionItemsHint =
        ref.read(optimisticCartProvider.notifier).hasPendingFor(transaction.id)
        ? null
        : () {
            final lines = ref
                .read(posCartDisplayItemsProvider)
                .where((i) => !OptimisticCartIds.isOptimistic(i.id))
                .toList();
            return lines.isEmpty ? null : lines;
          }();

    return await controller.handleCompleteTransaction(
      transaction: transaction,
      immediateCompletion: immediateCompletion,
      startCompleteTransactionFlow: startCompleteTransactionFlow,
      applyDiscount: applyDiscount,
      refreshTransactionItems: refreshTransactionItems,
      discountController: discountController,
      afterCheckoutSaleCleanup: _resetCheckoutAfterSuccessfulSale,
      transactionItemsHint: transactionItemsHint,
      overrideAlreadyPaid: overrideAlreadyPaid,
      showSuccessSnackBar: showSuccessSnackBar,
      onPaymentConfirmed: onPaymentConfirmed != null
          ? () {
              onPaymentConfirmed();
              newTransaction(
                typeOfThisTransactionIsExpense:
                    ProxyService.box.isOrdering() ?? false,
              );
            }
          : null,
      onPaymentFailed: onPaymentFailed,
    );
  }

  Widget _buildSmallScreenLayout({required bool showCart}) {
    return ViewModelBuilder<CoreViewModel>.reactive(
      viewModelBuilder: () => CoreViewModel(),
      builder: (context, model, child) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              onWillPop(
                context: context,
                navigationPurpose: NavigationPurpose.home,
                message: context.flipperL10n.goHomeQuestion,
              );
            }
          },
          child: !showCart
              ? CheckoutProductView(
                  widget: widget,
                  tabController: tabController!,
                  textEditController: textEditController,
                  model: model,
                  onCompleteTransaction:
                      (
                        transaction,
                        immediateCompletion, [
                        onPaymentConfirmed,
                        onPaymentFailed,
                        double overrideAlreadyPaid = 0.0,
                      ]) async {
                        // Only MobileCheckoutScreen completes through here,
                        // and its success screen replaces the snackbar.
                        return await _handleCompleteTransaction(
                          transaction,
                          immediateCompletion,
                          onPaymentConfirmed,
                          onPaymentFailed,
                          overrideAlreadyPaid,
                          false,
                        );
                      },
                )
              : SafeArea(child: _buildQuickSellingView()),
        );
      },
    );
  }
}
