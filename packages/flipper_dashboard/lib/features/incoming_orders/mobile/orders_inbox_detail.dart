import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/action_row.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/branch_info.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/items_list.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/request_branch_names.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/status_delivery_info.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// One stock request, live: approvals, dispatch and receipts made on another
/// device show up here without leaving the page.
final stockRequestLiveProvider = StreamProvider.autoDispose
    .family<InventoryRequest?, String>((ref, requestId) {
      return ref
          .watch(branchServicesProvider)
          .strategy
          .requestStream(requestId: requestId);
    });

/// The branch on the other side of [request]: the requester for an incoming
/// request, the supplier for an outgoing one. Null while it loads.
String? ordersCounterpartName(
  WidgetRef ref,
  InventoryRequest request, {
  required bool isIncoming,
}) {
  if (isIncoming) {
    return requesterBranchName(
      request,
      lookedUp: ref.watch(transferBranchNameProvider(request.subBranchId)),
    );
  }
  return supplierBranchName(
    request,
    lookedUp: ref.watch(transferBranchNameProvider(request.mainBranchId)),
  );
}

/// The phone page for one request: who and what at the top, the items, and
/// the one or two things to do pinned to the bottom (Approve, Send, Receive).
class OrdersInboxDetailScreen extends ConsumerWidget {
  const OrdersInboxDetailScreen({
    super.key,
    required this.initial,
    required this.activeBranch,
    required this.isIncoming,
  });

  /// The row tapped in the list; shown at once, then replaced by the live
  /// document.
  final InventoryRequest initial;
  final Branch activeBranch;
  final bool isIncoming;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final request =
        ref.watch(stockRequestLiveProvider(initial.id)).value ?? initial;
    final other = ordersCounterpartName(ref, request, isIncoming: isIncoming);

    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: requestReference(request),
        subtitle: other,
        trailing: OrdersStatusChip(status: transferDisplayStatus(request)),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                MposCard(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: BranchInfo(
                    request: request,
                    activeBranch: activeBranch,
                    isIncoming: isIncoming,
                    embedded: true,
                  ),
                ),
                const SizedBox(height: 12),
                MposCard(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: ItemsList(request: request, isIncoming: isIncoming),
                ),
                const SizedBox(height: 12),
                MposCard(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: StatusDeliveryInfo(request: request),
                ),
                if (request.orderNote?.isNotEmpty ?? false) ...[
                  const SizedBox(height: 12),
                  OrderNote(request: request),
                ],
              ],
            ),
          ),
          _DetailFooter(request: request, isIncoming: isIncoming),
        ],
      ),
    );
  }
}

/// The actions, always in reach above the home indicator. Each row hides
/// itself when it has nothing to offer.
class _DetailFooter extends StatelessWidget {
  const _DetailFooter({required this.request, required this.isIncoming});

  final InventoryRequest request;
  final bool isIncoming;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: PosTokens.surface,
        boxShadow: [
          BoxShadow(
            color: Color(0x0F0F172A),
            blurRadius: 16,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isIncoming)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: ActionRow(request: request, phoneFooter: true),
              ),
            TransferFollowUpRow(
              request: request,
              isIncoming: isIncoming,
              phoneFooter: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            ),
          ],
        ),
      ),
    );
  }
}
