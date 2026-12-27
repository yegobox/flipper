import 'dart:async';
import 'dart:math' as math;

import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/providers/customer_provider.dart';
import 'package:flipper_dashboard/controllers/checkout_controller.dart';
import 'package:flipper_dashboard/mixins/previewCart.dart';
import 'package:flipper_dashboard/mixins/transaction_computation_mixin.dart';
import 'package:flipper_dashboard/refresh.dart';
import 'package:flipper_dashboard/utils/customer_pay_gate.dart';
import 'package:flipper_dashboard/utils/resume_transaction_helper.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/ticket_resume_guard.dart';
import 'package:flipper_models/providers/cached_pending_cart_transaction_provider.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/tickets_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_models/services/resume_transaction_service.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Runs the same sale-completion path as [QuickSellingView] Pay
/// ([startCompleteTransactionFlow] via [CheckoutController]) for a ticket
/// opened from the Tickets list when Ticket Review + Handover workflow is on.
Future<void> runTicketWorkflowCompleteFromList(
  BuildContext context,
  WidgetRef ref,
  ITransaction ticket,
) async {
  await Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _TicketWorkflowCompleteHost(ticket: ticket),
    ),
  );
}

class _TicketWorkflowCompleteHost extends ConsumerStatefulWidget {
  const _TicketWorkflowCompleteHost({required this.ticket});

  final ITransaction ticket;

  @override
  ConsumerState<_TicketWorkflowCompleteHost> createState() =>
      _TicketWorkflowCompleteHostState();
}

class _TicketWorkflowCompleteHostState
    extends ConsumerState<_TicketWorkflowCompleteHost>
    with
        TextEditingControllersMixin,
        TransactionMixinOld,
        PreviewCartMixin,
        TransactionComputationMixin,
        Refresh {
  var _started = false;
  ProviderContainer? _container;

  /// Set once [_afterCheckoutSaleCleanup] has run, i.e. the sale really was
  /// marked complete and has already unwound the cart pin itself.
  var _saleCompleted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _started) return;
      _container = ref.container;
      _started = true;
      unawaited(_run());
    });
  }

  Future<void> _run() async {
    final ticket = widget.ticket;
    try {
      final branchId = ProxyService.box.getBranchId() ?? ticket.branchId ?? '';
      final agentId = ProxyService.box.getUserId();
      if (branchId.isEmpty || agentId == null || agentId.isEmpty) {
        throw Exception('Missing branch or agent for completion');
      }

      // Capture park time before resume bumps lastTouched.
      final parkedAt = ticket.lastTouched ?? ticket.createdAt ?? DateTime.now();

      await ResumeTransactionService.resume(
        ticket: ticket,
        branchId: branchId,
        agentId: agentId,
      );

      await TransactionInitializationHelper.initializeCustomer(
        ref,
        ticket,
        replaceSession: true,
      );
      primePosCartForTransactionWidget(
        ref,
        isExpense: false,
        transaction: ticket,
      );

      final seedItems = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            transactionId: ticket.id,
            branchId: branchId,
            active: true,
          );

      ticket.status = PENDING;
      ref.read(settlingTillTicketProvider.notifier).state = SettlingTillTicket(
        transactionId: ticket.id,
        displayRef: _ticketDisplayRef(ticket),
        creatorName: FlipperL10n.current.posSwitchStaff,
        createdAt: parkedAt,
        branchId: branchId,
        ticketName: ticket.ticketName,
        ticketNote: ticket.note,
        seedItems: seedItems,
        ticketSnapshot: ticket,
      );

      await TransactionInitializationHelper.initializeSession(
        ref: ref,
        transaction: ticket,
      );

      // Floor the fetched records with cashReceived on a loan, like
      // QuickSellingView / MobileCheckoutScreen / CheckOut do: the payment-line
      // persist is deferred and fire-and-forget, so a lagging fetch would
      // under-count a resumed loan's earlier installment and re-park a ticket
      // that this completion just paid off.
      final fetchedPaid = await fetchNonCreditPaid(ticket.id);
      final alreadyPaid = ticket.isLoan == true
          ? math.max(fetchedPaid, ticket.cashReceived ?? 0.0)
          : fetchedPaid;
      final total = ticket.subTotal ?? 0.0;
      updatePaymentRemainder(
        ref: ref,
        transaction: ticket,
        total: total,
        overrideAlreadyPaid: alreadyPaid,
        receivedAmountController: receivedAmountController,
        lastAutoSetAmount: 0,
      );

      Customer? attachedCustomerHint;
      final customerId = ticket.customerId;
      if (customerId != null && customerId.isNotEmpty) {
        attachedCustomerHint = ref
            .read(attachedCustomerProvider(customerId))
            .asData
            ?.value;
      }

      final customerError = missingCustomerDetailsForPay(
        transaction: ticket,
        attachedCustomer: attachedCustomerHint,
        typedName: ref.read(customerNameControllerProvider).text,
        typedPhone: customerPhoneNumberController.text,
        pleaseEnterCustomerName:
            FlipperL10n.current.ticketCompleteEnterCustomerName,
        phoneRequiredWhenTinMissing:
            FlipperL10n.current.ticketCompletePhoneRequiredNoTin,
      );
      if (customerError != null) {
        throw Exception(customerError);
      }

      final transactionItemsHint =
          ref.read(optimisticCartProvider.notifier).hasPendingFor(ticket.id)
          ? null
          : seedItems;

      final controller = CheckoutController(ref: ref, context: context);
      await controller.handleCompleteTransaction(
        transaction: ticket,
        immediateCompletion: false,
        startCompleteTransactionFlow: startCompleteTransactionFlow,
        applyDiscount: applyDiscount,
        refreshTransactionItems: refreshTransactionItems,
        discountController: discountController,
        transactionItemsHint: transactionItemsHint,
        overrideAlreadyPaid: alreadyPaid,
        afterCheckoutSaleCleanup: _afterCheckoutSaleCleanup,
      );

      if (!mounted) return;
      ref.invalidate(ticketsStreamProvider);
      showCustomSnackBarUtil(
        context,
        FlipperL10n.current.ticketCompleteDone,
        type: NotificationType.success,
      );
      Navigator.of(context).pop();
    } catch (e, st) {
      talker.error('Ticket workflow complete failed: $e', st);
      if (mounted) {
        final message = e is TicketAlreadyPaidException
            ? FlipperL10n.current.ticketAlreadyPaid
            : e.toString().replaceFirst(RegExp(r'^Exception: '), '');
        showCustomSnackBarUtil(
          context,
          message.isEmpty ? FlipperL10n.current.ticketCompleteFailed : message,
          type: NotificationType.error,
        );
        Navigator.of(context).pop();
      }
    } finally {
      // Clear settling even if this host unmounted mid-flow — otherwise the
      // next POS surface stays stuck on a completed/aborted ticket.
      final container = _container;
      if (container != null) {
        container.read(settlingTillTicketProvider.notifier).state = null;
      } else if (mounted) {
        ref.read(settlingTillTicketProvider.notifier).state = null;
      }
      // Clearing settling while the resume pin survives is what produced the
      // unpayable checkout: the cart keeps resolving to this ticket through
      // [pinnedPosCartTransactionIdProvider] while Pay targets the operator's
      // own pending cart, so completion dies in the persisted-cart poll
      // ("cart not fully persisted … displayTxnIds={<this ticket>}").
      // The success path unwinds the pin in [_afterCheckoutSaleCleanup]; this
      // covers every abort before that (resume threw, customer gate rejected,
      // Pay failed, host disposed mid-flow).
      if (!_saleCompleted && container != null) {
        clearPinnedPosCartTransactionIfContainer(
          container,
          transactionId: widget.ticket.id,
        );
      }
    }
  }

  Future<void> _afterCheckoutSaleCleanup(ITransaction transaction) async {
    _saleCompleted = true;
    ProxyService.box.writeBool(key: 'transactionInProgress', value: false);
    ProxyService.box.writeBool(key: 'transactionCompleting', value: false);

    // This host resumed the ticket by PINNING the cart to it (and caching it)
    // via [primePosCartForTransactionWidget]. The pin outranks the pending-cart
    // cache, is never re-validated against status, and its provider is not
    // autoDispose — so leaving it on a now-completed ticket keeps resolving the
    // cart to that sale's still-`active` lines until the app restarts. Unwind it
    // exactly like the other completion paths do (see
    // `_resetCheckoutAfterSuccessfulSale` in checkout.dart and
    // `_onQuickSellComplete` in QuickSellingView).
    ref.read(suppressedCartTransactionIdProvider.notifier).state =
        transaction.id;
    clearPinnedPosCartTransactionIfWidget(ref, transactionId: transaction.id);
    // Only drop the cache when it still points at the completed ticket:
    // [markTransactionAsCompleted] has already primed the *next* pending cart
    // here, and clearing that would leave the header falling back to the stale
    // stream row.
    final isExpense = ProxyService.box.isOrdering() ?? false;
    final cachedPending = ref.read(
      cachedPendingCartTransactionProvider(isExpense),
    );
    if (cachedPending != null && cachedPending.id == transaction.id) {
      clearCachedPendingCartTransactionWidget(ref, isExpense: isExpense);
    }

    final branchId = ProxyService.box.getBranchId() ?? '0';
    ref.invalidate(
      transactionItemsStreamProvider(
        transactionId: transaction.id,
        branchId: branchId,
      ),
    );
    ref.invalidate(
      pendingTransactionStreamProvider(
        isExpense: ProxyService.box.isOrdering() ?? false,
      ),
    );
    ref
        .read(optimisticCartProvider.notifier)
        .clearForTransaction(transaction.id);
    ref.invalidate(ticketsStreamProvider);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.black54,
        body: Center(
          child: Material(
            borderRadius: BorderRadius.circular(12),
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 36,
                    height: 36,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    context.flipperL10n.ticketCompleteInProgress,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _ticketDisplayRef(ITransaction ticket) {
  final r = ticket.reference?.trim();
  if (r != null && r.isNotEmpty) return r.toUpperCase();
  if (ticket.id.length >= 6) {
    return ticket.id.substring(0, 6).toUpperCase();
  }
  return ticket.id.toUpperCase();
}
