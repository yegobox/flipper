// ignore_for_file: unused_result

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/SnackBarMixin.dart';
import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
import 'package:flipper_dashboard/features/incoming_orders/providers/incoming_orders_provider.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/request_branch_names.dart';
import 'package:flipper_dashboard/features/production_output/services/production_output_service.dart';
import 'package:flipper_dashboard/features/production_output/widgets/work_order_bottom_sheet.dart';
import 'package:flipper_dashboard/features/production_output/widgets/work_order_form.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/receive_transfer_dialog.dart';
import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:flipper_ui/dialogs/ProduceSelectionDialog.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/all_models.dart' as models;
import 'package:flipper_dashboard/features/transfer_handover/dispatch_sheet.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_sheets.dart';
import 'package:flipper_dashboard/features/transfer_handover/receive_flow_screen.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';

/// The branch told that its request was declined: the requester. Read from
/// the document's `subBranchId` (always there), not the resolved `branch`,
/// which the live phone detail page does not have.
String? voidSmsRequesterBranchId(InventoryRequest request) {
  final id = request.subBranchId ?? request.branch?.id;
  return id == null || id.isEmpty ? null : id;
}

class ActionRow extends ConsumerWidget
    with StockRequestApprovalLogic, SnackBarMixin {
  final InventoryRequest request;

  /// The phone detail page's pinned footer: Approve full width on top, the
  /// rest quiet below it.
  final bool phoneFooter;

  const ActionRow({Key? key, required this.request, this.phoneFooter = false})
    : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFullyApproved = request.status == RequestStatus.approved;
    final isProcessing = request.status == RequestStatus.processing;
    final isPending = request.status == RequestStatus.pending;
    // A partly approved request still has lines to send, so it keeps Approve
    // (Void stays off: some stock already moved).
    final isPartial = request.status == RequestStatus.partiallyApproved;

    // Approved history / non-actionable: no footer (handoff §6).
    if (isFullyApproved || (!isPending && !isProcessing && !isPartial)) {
      return const SizedBox.shrink();
    }

    final itemsAsync =
        request.transactionItems != null && request.transactionItems!.isNotEmpty
        ? AsyncValue.data(request.transactionItems!)
        : ref.watch(transactionItemsProvider(request.id));
    final l10n = context.flipperL10n;

    return itemsAsync.when(
      loading: () => _ActionsBar(
        phone: phoneFooter,
        children: [
          _OmBtn(
            onPressed: null,
            icon: Icons.factory_outlined,
            label: l10n.incomingOrdersProduce,
            variant: _OmBtnVariant.ghost,
          ),
          _OmBtn(
            onPressed: null,
            icon: Icons.check_circle_outline,
            label: l10n.incomingOrdersApprove,
            variant: _OmBtnVariant.primary,
          ),
          _OmBtn(
            onPressed: null,
            icon: Icons.cancel_outlined,
            label: l10n.incomingOrdersVoid,
            variant: _OmBtnVariant.voidDisabled,
          ),
        ],
      ),
      error: (_, __) => const SizedBox.shrink(),
      data: (items) {
        final canManageOrders = ref.watch(sideMenuShowIncomingOrdersProvider);
        final hasApprovedItems = items.any(
          (item) => (item.quantityApproved ?? 0) > 0,
        );
        final voidDisabled =
            !canManageOrders || hasApprovedItems || isProcessing;
        // Approve stays open while in production: the sender may send what
        // it has whenever it is ready (approval accepts `processing`), and a
        // Finish production that never lands must not leave it stuck.
        final approveDisabled = !canManageOrders || isFullyApproved;
        final produceDisabled = !canManageOrders;

        return _ActionsBar(
          phone: phoneFooter,
          children: [
            _OmBtn(
              onPressed: produceDisabled
                  ? null
                  : isProcessing
                  ? () => _handleFinishProduction(context, ref)
                  : () => _handleProduce(context, ref, items),
              icon: isProcessing ? Icons.check : Icons.factory_outlined,
              label: isProcessing
                  ? l10n.incomingOrdersFinishProduction
                  : l10n.incomingOrdersProduce,
              variant: _OmBtnVariant.ghost,
              isDisabled: produceDisabled,
            ),
            _OmBtn(
              onPressed: approveDisabled
                  ? null
                  : () => _handleApproveRequest(context, ref, request, items),
              icon: Icons.check_circle_outline,
              label: l10n.incomingOrdersApprove,
              variant: _OmBtnVariant.primary,
              isDisabled: approveDisabled,
            ),
            _OmBtn(
              onPressed: voidDisabled ? null : () => _voidRequest(context, ref),
              icon: Icons.cancel_outlined,
              label: l10n.incomingOrdersVoid,
              variant: voidDisabled
                  ? _OmBtnVariant.voidDisabled
                  : _OmBtnVariant.ghost,
              isDisabled: voidDisabled,
            ),
          ],
        );
      },
    );
  }

  /// [items]: the lines [build] resolved (embedded, or loaded when the
  /// request has none embedded), so the summary counts what will be sent.
  Future<void> _handleApproveRequest(
    BuildContext context,
    WidgetRef ref,
    InventoryRequest request,
    List<TransactionItem> items,
  ) async {
    if (!ref.read(sideMenuShowIncomingOrdersProvider)) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.incomingOrdersNoApprovePermission,
        type: NotificationType.error,
      );
      return;
    }
    final choice = await showDispatchSheet(
      context,
      destinationName:
          requesterBranchName(
            request,
            lookedUp: ref.read(transferBranchNameProvider(request.subBranchId)),
          ) ??
          context.flipperL10n.branch,
      summary: context.flipperL10n.deliveryItemsSummary(
        items.length,
        items.fold<int>(
          0,
          (sum, i) => sum + (i.quantityRequested ?? i.qty.round()),
        ),
      ),
      // A driver only on the two-step flow (older half-sent requests finish
      // the one-step way and have no receive step to hand over in).
      offerDriver: usesTransferReceiptStep(request),
    );
    if (!context.mounted) return;
    final confirmApprove = choice != null;

    if (confirmApprove == true) {
      try {
        await approveRequest(
          request: request,
          context: context,
          driver: choice!.driver,
        );
        final stringValue = ref.read(stringProvider);
        ref.refresh(
          stockRequestsProvider(
            status: RequestStatus.pending,
            search: stringValue?.isNotEmpty == true ? stringValue : null,
          ),
        );
      } catch (e, s) {
        // approveRequest already told the user; keep the cause for PostHog.
        talker.error('Approve failed for ${request.id}', e, s);
        reportException(
          e,
          s,
          type: 'stock_approval',
          properties: {'step': 'approve_tap', 'request_id': request.id},
        );
      }
    }
  }

  void _voidRequest(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmTokens.radius),
          ),
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: OmTokens.red, size: 24),
              const SizedBox(width: 12),
              Text(
                context.flipperL10n.incomingOrdersVoidRequest,
                style: OmTokens.text(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.flipperL10n.incomingOrdersVoidConfirm,
                style: OmTokens.text(fontSize: 16, color: OmTokens.ink2),
              ),
              const SizedBox(height: 8),
              Text(
                context.flipperL10n.actionCannotBeUndone,
                style: OmTokens.text(fontSize: 14, color: OmTokens.muted),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                context.flipperL10n.cancel,
                style: OmTokens.text(
                  color: OmTokens.muted,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () async {
                final l10n = context.flipperL10n;
                try {
                  await ProxyService.strategy.updateStockRequest(
                    stockRequestId: request.id,
                    status: RequestStatus.voided,
                  );

                  // Keep the voided request for history / audit — do not delete.

                  try {
                    final requesterId = voidSmsRequesterBranchId(request);
                    final requesterConfig = requesterId == null
                        ? null
                        : await SmsNotificationService.getBranchSmsConfig(
                            requesterId,
                          );
                    if (requesterConfig?.smsPhoneNumber != null) {
                      await SmsNotificationService.sendOrderRequestNotification(
                        receiverBranchId: requesterId!,
                        orderDetails: l10n.incomingOrdersDeclinedSms(
                          request.id.substring(0, 5),
                        ),
                        requesterPhone: requesterConfig!.smsPhoneNumber!,
                      );
                    }
                  } catch (smsError) {
                    talker.error('Failed to send SMS notification: $smsError');
                  }

                  final stringValue = ref.read(stringProvider);
                  ref.refresh(
                    stockRequestsProvider(
                      status: RequestStatus.voided,
                      search: stringValue?.isNotEmpty == true
                          ? stringValue
                          : null,
                    ),
                  );
                  Navigator.of(context).pop();
                  showCustomSnackBar(
                    context,
                    l10n.incomingOrdersVoidSuccess,
                    type: NotificationType.warning,
                  );
                } catch (e, s) {
                  talker.error(s);
                  showCustomSnackBar(
                    context,
                    l10n.incomingOrdersVoidFailed(e.toString()),
                    type: NotificationType.error,
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: OmTokens.red,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OmTokens.radiusXs),
                ),
              ),
              child: Text(
                context.flipperL10n.incomingOrdersVoidRequest,
                style: OmTokens.text(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _handleFinishProduction(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final l10n = context.flipperL10n;
    try {
      final store = ProxyService.strategy;
      await store.updateStockRequest(
        stockRequestId: request.id,
        status: RequestStatus.pending,
      );
      // Only say it is done once the request reads back as no longer in
      // production: the write can be skipped (no Ditto yet) without throwing.
      final after = (await store.requests(requestId: request.id)).firstOrNull;
      if (after?.status == RequestStatus.processing) {
        throw StateError(
          'request ${request.id} still processing after Finish production',
        );
      }

      final stringValue = ref.read(stringProvider);
      final search = stringValue?.isNotEmpty == true ? stringValue : null;
      ref.refresh(
        stockRequestsProvider(status: RequestStatus.processing, search: search),
      );
      ref.refresh(
        stockRequestsProvider(status: RequestStatus.pending, search: search),
      );

      showCustomSnackBar(
        context,
        l10n.incomingOrdersProductionFinished,
        type: NotificationType.success,
      );
    } catch (e) {
      talker.error('Error finishing production: $e');
      showCustomSnackBar(
        context,
        l10n.incomingOrdersFinishProductionFailed,
        type: NotificationType.error,
      );
    }
  }

  Future<void> _handleProduce(
    BuildContext context,
    WidgetRef ref,
    List<models.TransactionItem> items,
  ) async {
    if (items.isEmpty) return;

    if (items.length == 1) {
      final item = items.first;
      if (!context.mounted) return;

      WorkOrderBottomSheet.show(
        context: context,
        ref: ref,
        workOrderId: null,
        initialVariantId: item.variantId,
        initialVariantName: item.name,
        initialPlannedQuantity: item.qty.toDouble(),
        onSubmit: (data) async {
          await ProductionOutputService().createWorkOrder(
            variantId: data['variantId'] as String,
            variantName: data['variantName'] as String?,
            plannedQuantity: data['plannedQuantity'] as double,
            targetDate: data['targetDate'] as DateTime,
            shiftId: data['shiftId'] as String?,
            notes: data['notes'] as String?,
            materials: data['materials'] as List<models.WorkOrderMaterial>,
          );

          await ProxyService.strategy.updateStockRequest(
            stockRequestId: request.id,
            status: RequestStatus.processing,
          );

          final stringValue = ref.read(stringProvider);
          ref.refresh(
            stockRequestsProvider(
              status: RequestStatus.pending,
              search: stringValue?.isNotEmpty == true ? stringValue : null,
            ),
          );
        },
      );
      return;
    }

    bool isFirstSubmission = true;

    await showProduceSelectionDialog(
      context: context,
      items: items,
      onProduce: (item, formData) async {
        await ProductionOutputService().createWorkOrder(
          variantId: formData['variantId'] as String,
          variantName: formData['variantName'] as String?,
          plannedQuantity: formData['plannedQuantity'] as double,
          targetDate: formData['targetDate'] as DateTime,
          shiftId: formData['shiftId'] as String?,
          notes: formData['notes'] as String?,
          materials: formData['materials'] as List<models.WorkOrderMaterial>,
        );

        if (isFirstSubmission) {
          await ProxyService.strategy.updateStockRequest(
            stockRequestId: request.id,
            status: RequestStatus.processing,
          );
          isFirstSubmission = false;
        }
      },
      formBuilder:
          ({
            String? initialVariantId,
            String? initialVariantName,
            double? initialPlannedQuantity,
            Future<void> Function(Map<String, dynamic>)? onSubmit,
            VoidCallback? onCancel,
          }) {
            return WorkOrderForm(
              initialVariantId: initialVariantId,
              initialVariantName: initialVariantName,
              initialPlannedQuantity: initialPlannedQuantity,
              onSubmit: onSubmit,
              onCancel: onCancel,
            );
          },
    );

    final stringValue = ref.read(stringProvider);
    ref.refresh(
      stockRequestsProvider(
        status: RequestStatus.pending,
        search: stringValue?.isNotEmpty == true ? stringValue : null,
      ),
    );
  }
}

/// Transfer actions after dispatch, for either side of a request:
/// **Receive** (requester, while anything is in transit) and **Retry EBM sync**
/// (whichever side has an RRA leg that has not gone through).
class TransferFollowUpRow extends ConsumerStatefulWidget {
  const TransferFollowUpRow({
    super.key,
    required this.request,
    required this.isIncoming,
    this.padding = EdgeInsets.zero,
    this.phoneFooter = false,
  });

  final InventoryRequest request;

  /// See [ActionRow.phoneFooter].
  final bool phoneFooter;

  /// True on the sender's (Incoming) side; false on the requester's.
  final bool isIncoming;

  /// Applied only when the row shows anything.
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<TransferFollowUpRow> createState() =>
      _TransferFollowUpRowState();
}

class _TransferFollowUpRowState extends ConsumerState<TransferFollowUpRow>
    with StockTransferReceiveLogic {
  bool _busy = false;

  @override
  DatabaseSyncInterface get transferStore =>
      ref.read(branchServicesProvider).strategy;

  String? get _myBranchId => widget.isIncoming
      ? widget.request.mainBranchId
      : widget.request.subBranchId;

  List<TransferRraLeg> get _unsyncedLegs => [
    for (final leg in [
      ...widget.request.rraOutLegs,
      ...widget.request.rraInLegs,
    ])
      // Dropped legs (taken back, or the branch is off EBM) have nothing
      // to send: no Retry EBM for them.
      if (!leg.isDone && leg.branchId == _myBranchId) leg,
  ];

  Future<void> _receive() async {
    final l10n = context.flipperL10n;
    if (!ref.read(sideMenuShowIncomingOrdersProvider)) {
      showErrorNotification(context, l10n.incomingOrdersNoApprovePermission);
      return;
    }
    // Phones get the full-screen flow (driver handover, then counting).
    if (MediaQuery.sizeOf(context).width < 600) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => ReceiveFlowScreen(request: widget.request),
        ),
      );
      return;
    }
    // Desktop: the driver's 6 digits first when a driver carried it.
    TransferHandoverProof? proof;
    if (transferNeedsHandover(widget.request)) {
      final l10n = context.flipperL10n;
      final attempts = HandoverAttempts.shared;
      final id = widget.request.id;
      final ok = await showHandoverCodeSheet(
        context,
        driverName: widget.request.driverName ?? '',
        check: (code) {
          final locked = attempts.lockedFor(id);
          if (locked > 0) return l10n.handoverErrorTooMany(locked);
          final now = DateTime.now();
          if (verifyHandover(widget.request, code, now) != HandoverCheck.ok) {
            attempts.wrong(id);
            return l10n.handoverErrorInvalid;
          }
          attempts.accepted(id);
          proof = TransferHandoverProof.verified(
            method: HandoverMethod.code,
            driverUserId: widget.request.driverUserId!,
            code: code,
            checkedAt: now,
          );
          return null;
        },
        // The driver's phone is dead or has no Flipper: a manager says why
        // and the transfer can still be received here.
        onSkip: () async {
          final reason = await showHandoverOverrideSheet(
            context,
            driverName: widget.request.driverName ?? '',
          );
          if (reason == null || !mounted) return false;
          proof = TransferHandoverProof.override(
            byUserId: ref.read(handoverUserIdProvider),
            reason: reason,
          );
          return true;
        },
      );
      if (ok != true || proof == null || !mounted) return;
    }
    if (!mounted) return;
    final arrived = await ReceiveTransferDialog.show(context, widget.request);
    if (arrived == null || !mounted) return;
    // The claim write moves this transfer out of the list, so this row is
    // usually gone when the result comes back: tell the operator through the
    // app's root navigator, which outlives it.
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    BuildContext? toastContext() => mounted
        ? context
        : rootContext.mounted
        ? rootContext
        : null;
    setState(() => _busy = true);
    try {
      final result = await receiveTransfer(
        requestId: widget.request.id,
        receivedByItemId: arrived,
        userId: ref.read(branchServicesProvider).box.getUserId(),
        handover: proof,
      );
      final toast = toastContext();
      if (toast == null) {
        talker.info(
          'Transfer ${widget.request.id} received '
          '(${result.receivedUnits} in, ${result.lostUnits} lost, '
          'rra ${result.rra.succeeded}); nowhere left to show it',
        );
        return;
      }
      if (!result.didAnything && result.failedLines == 0) {
        showWarningNotification(toast, l10n.transferNothingToReceive);
      } else if (result.failedLines > 0) {
        showErrorNotification(toast, l10n.transferReceivePartialFailure);
      } else if (!result.rra.succeeded) {
        showWarningNotification(
          toast,
          result.rra.message ?? userFacingBranchTransferRraFailure(),
        );
      } else {
        showSuccessNotification(
          toast,
          result.lostUnits > 0
              ? l10n.transferReceivedWithLoss(
                  result.receivedUnits,
                  result.lostUnits,
                )
              : l10n.transferReceived(result.receivedUnits),
        );
      }
    } catch (e, s) {
      talker.error('Transfer receive failed', e, s);
      final toast = toastContext();
      if (toast != null) {
        showErrorNotification(toast, l10n.transferReceivePartialFailure);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryEbm() async {
    final branchId = _myBranchId;
    if (branchId == null) return;
    final l10n = context.flipperL10n;
    setState(() => _busy = true);
    try {
      final before = _unsyncedLegs.length;
      final synced = await retryPendingTransferLegs(
        branchId: branchId,
        requests: [widget.request],
      );
      if (!mounted) return;
      if (synced >= before) {
        showSuccessNotification(context, l10n.transferEbmSynced);
      } else {
        showWarningNotification(context, l10n.transferEbmStillFailing);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canReceive =
        !widget.isIncoming && isTransferInTransit(widget.request);
    final canRetry = _unsyncedLegs.isNotEmpty;
    // The sender is done once it has sent: only the other branch can close it.
    final waiting = widget.isIncoming && isTransferInTransit(widget.request);
    if (!canReceive && !canRetry && !waiting) return const SizedBox.shrink();
    final l10n = context.flipperL10n;
    final note = waiting ? _WaitingNote(request: widget.request) : null;
    if (!canReceive && !canRetry) {
      return Padding(padding: widget.padding, child: note);
    }
    final bar = _ActionsBar(
      phone: widget.phoneFooter,
      children: [
        if (canRetry)
          _OmBtn(
            onPressed: _busy ? null : _retryEbm,
            icon: Icons.sync,
            label: l10n.transferRetryEbm,
            variant: _OmBtnVariant.ghost,
          ),
        if (canReceive)
          _OmBtn(
            onPressed: _busy ? null : _receive,
            icon: Icons.inventory_2_outlined,
            label: l10n.transferReceive,
            variant: _OmBtnVariant.primary,
          ),
      ],
    );
    return Padding(
      padding: widget.padding,
      child: note == null
          ? bar
          : Column(mainAxisSize: MainAxisSize.min, children: [note, bar]),
    );
  }
}

/// "Waiting for Remera to confirm" on the sender's side of a transfer.
class _WaitingNote extends ConsumerWidget {
  const _WaitingNote({required this.request});

  final InventoryRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final name =
        requesterBranchName(request) ??
        ref.watch(transferBranchNameProvider(request.subBranchId));
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        children: [
          const Icon(
            Icons.local_shipping_outlined,
            size: 18,
            color: PosTokens.blue,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name == null
                  ? l10n.handoverWaitingForReceiver
                  : l10n.transferWaitingForBranch(name),
              style: PosTokens.body.copyWith(color: PosTokens.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

enum _OmBtnVariant { ghost, primary, voidDisabled }

class _ActionsBar extends StatelessWidget {
  const _ActionsBar({required this.children, this.phone = false});

  final List<_OmBtn> children;

  /// One full-width primary (52 px) above the other actions; no divider,
  /// since the footer it sits in already separates it from the page.
  final bool phone;

  @override
  Widget build(BuildContext context) {
    if (phone) return _phoneLayout();
    return LayoutBuilder(
      builder: (context, constraints) {
        final stretch = constraints.maxWidth < OmTokens.compactBreakpoint;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.only(top: 16),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: OmTokens.line)),
          ),
          child: wrapActions(
            context: context,
            width: constraints.maxWidth,
            stretch: stretch,
          ),
        );
      },
    );
  }

  Widget _phoneLayout() {
    final primary = children
        .where((b) => b.variant == _OmBtnVariant.primary)
        .toList();
    final rest = children
        .where((b) => b.variant != _OmBtnVariant.primary)
        .toList();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final b in primary) SizedBox(height: 52, child: b),
          if (primary.isNotEmpty && rest.isNotEmpty) const SizedBox(height: 10),
          if (rest.isNotEmpty)
            Row(
              children: [
                for (var i = 0; i < rest.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: SizedBox(height: 44, child: rest[i])),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget wrapActions({
    required BuildContext context,
    required double width,
    required bool stretch,
  }) {
    if (!stretch) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            children[i],
          ],
        ],
      );
    }
    final rows = _rowsThatFit(context, width);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: 10),
          Row(
            children: [
              for (var i = 0; i < rows[r].length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: rows[r][i]),
              ],
            ],
          ),
        ],
      ],
    );
  }

  /// Splits the buttons into rows of equal-width buttons, starting a new row
  /// when a share would be too narrow for a label.
  List<List<_OmBtn>> _rowsThatFit(BuildContext context, double width) {
    final rows = <List<_OmBtn>>[];
    var widest = 0.0;
    for (final button in children) {
      final needs = button.naturalWidth(context);
      final row = rows.isEmpty ? null : rows.last;
      final count = (row?.length ?? 0) + 1;
      final share = (width - 10 * (count - 1)) / count;
      final fits = share >= (needs > widest ? needs : widest);
      if (row != null && fits) {
        row.add(button);
        if (needs > widest) widest = needs;
      } else {
        rows.add([button]);
        widest = needs;
      }
    }
    return rows;
  }
}

class _OmBtn extends StatelessWidget {
  const _OmBtn({
    required this.onPressed,
    required this.icon,
    required this.label,
    required this.variant,
    this.isDisabled = false,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String label;
  final _OmBtnVariant variant;
  final bool isDisabled;

  static const double _iconSize = 18;
  static const double _iconGap = 8;
  static const double _hPad = 16;

  static TextStyle _labelStyle([Color? color]) =>
      OmTokens.text(fontSize: 14, fontWeight: FontWeight.w700, color: color);

  /// Width at which the label shows in full.
  double naturalWidth(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(_labelStyle()),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    // 2 px of border, 1 px so rounding never brings the ellipsis back.
    final width = painter.width + _iconSize + _iconGap + 2 * _hPad + 3;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final disabled = isDisabled || onPressed == null;
    late Color bg;
    late Color fg;
    late Color border;

    switch (variant) {
      case _OmBtnVariant.ghost:
        bg = OmTokens.surface;
        fg = OmTokens.ink2;
        border = OmTokens.line2;
        break;
      // Brand blue: actions are never green (green only means stock/gain).
      case _OmBtnVariant.primary:
        bg = PosTokens.blue;
        fg = Colors.white;
        border = Colors.transparent;
        break;
      case _OmBtnVariant.voidDisabled:
        bg = OmTokens.surface2;
        fg = OmTokens.faint;
        border = OmTokens.line2;
        break;
    }

    if (disabled && variant != _OmBtnVariant.voidDisabled) {
      fg = OmTokens.faint;
      bg = OmTokens.surface2;
      border = OmTokens.line2;
    }

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(OmTokens.radiusSm),
      child: InkWell(
        onTap: disabled ? null : onPressed,
        borderRadius: BorderRadius.circular(OmTokens.radiusSm),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: _hPad, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(OmTokens.radiusSm),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: fg, size: _iconSize),
              const SizedBox(width: _iconGap),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _labelStyle(fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
