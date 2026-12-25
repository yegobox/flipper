import 'dart:async';

// ignore_for_file: unused_result

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/checkout.dart' show OrderStatus;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_desktop_view.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_host.dart';
import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/bulk_action_bar.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/om_segmented.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/online_orders_view.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/request_card.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';

/// Which list the screen shows. [toReceive] is stock sent to this branch that
/// it has not confirmed yet, whatever the status filter says; the same
/// requests are also under [outgoing]. [online] is orders from the public online
/// shop (`features/online_shop`), not stock requests.
enum OmDirection { incoming, outgoing, toReceive, online }

/// Heading above a tab's list.
String ordersListTitle(FlipperAppLocalizations l10n, OmDirection direction) =>
    switch (direction) {
      OmDirection.incoming => l10n.incomingOrdersReceivedOrders,
      OmDirection.toReceive => l10n.incomingOrdersToReceive,
      _ => l10n.incomingOrdersSentOrders,
    };

/// What an empty tab says.
String ordersEmptyTitle(
  FlipperAppLocalizations l10n,
  OmDirection direction,
  String status,
) => direction == OmDirection.toReceive
    ? l10n.incomingOrdersNothingToReceive
    : l10n.incomingOrdersNoRequests(status);

String ordersEmptyMessage(
  FlipperAppLocalizations l10n,
  OmDirection direction,
) => direction == OmDirection.toReceive
    ? l10n.incomingOrdersNothingToReceiveHint
    : l10n.incomingOrdersNothingToShow;

class IncomingOrdersScreen extends HookConsumerWidget {
  const IncomingOrdersScreen({Key? key, this.showTitle = true})
    : super(key: key);

  /// False when a [CustomAppBar] above already names the screen (mobile).
  final bool showTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stringValue = ref.watch(stringProvider);
    final status = ref.watch(requestStatusProvider);
    final search = stringValue?.isNotEmpty == true ? stringValue : null;
    final picked = useState(OmDirection.incoming);
    // Gates pagination so loadMore() fires once per scroll-to-bottom, not on
    // every settling scroll notification while parked at the end.
    final loadMoreGate = useRef(false);
    final orderStatus = ref.watch(orderStatusProvider);

    final incomingRequestsAsync = ref.watch(
      stockRequestsProvider(status: status, search: search),
    );
    final outgoingRequestsAsync = ref.watch(
      outgoingStockRequestsProvider(status: status, search: search),
    );
    final toReceiveProvider = outgoingStockRequestsProvider(
      status: RequestStatus.inTransit,
      search: search,
    );
    // Phones have their own inbox and never show this tab, so they don't pay
    // for a second list.
    final toReceiveAsync =
        MediaQuery.sizeOf(context).width < OmTokens.compactBreakpoint
        ? null
        : ref.watch(toReceiveProvider);
    final branchAsync = ref.watch(activeBranchProvider);
    // Finish this device's transfer receives (credits cut short, duplicates
    // another device already received), then re-send this branch's RRA legs
    // that never went through. Once per opening of Orders (and per branch),
    // never awaited: the screen does not wait on stock or the tax server.
    // The active branch's id is the one requests carry as mainBranchId /
    // subBranchId; the effect re-runs when the branch changes.
    final sweepBranchId = branchAsync.value?.id;
    useEffect(() {
      if (sweepBranchId != null && sweepBranchId.isNotEmpty) {
        final services = ref.read(branchServicesProvider);
        final sweeper = TransferReceiptSweeper(() => services.strategy);
        unawaited(
          sweeper
              .finishTransferReceipts(branchId: sweepBranchId)
              .then((_) => retryPendingTransferLegs(branchId: sweepBranchId)),
        );
      }
      return null;
    }, [sweepBranchId]);

    final shopAvailable = ref.watch(onlineShopAvailableProvider);
    // The Online tab goes away when the shop does (e.g. the business turned
    // personal); fall back to Incoming instead of showing its orders.
    final direction = !shopAvailable && picked.value == OmDirection.online
        ? OmDirection.incoming
        : picked.value;
    final isIncoming = direction == OmDirection.incoming;
    final isOnline = direction == OmDirection.online;
    final newOnline = shopAvailable
        ? ref.watch(newOnlineOrdersCountProvider)
        : 0;
    final isToReceive = direction == OmDirection.toReceive;
    final requestsAsync = isIncoming
        ? incomingRequestsAsync
        : isToReceive
        ? toReceiveAsync ?? const AsyncValue.loading()
        : outgoingRequestsAsync;
    final toReceiveCount = toReceiveAsync?.value?.length ?? 0;
    final l10n = context.flipperL10n;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth == 0 || constraints.maxHeight == 0) {
          return const SizedBox.shrink();
        }

        final compact = constraints.maxWidth < OmTokens.compactBreakpoint;

        void onStatusChanged(OrderStatus newStatus) {
          ref.read(orderStatusProvider.notifier).state = newStatus;
          ref.read(requestStatusProvider.notifier).state = switch (newStatus) {
            OrderStatus.pending => RequestStatus.pending,
            OrderStatus.approved => RequestStatus.approved,
            OrderStatus.inTransit => RequestStatus.inTransit,
            OrderStatus.fulfilled => RequestStatus.fulfilled,
          };
        }

        final listStatus = isToReceive ? RequestStatus.inTransit : status;
        final incomingProvider = stockRequestsProvider(
          status: status,
          search: search,
        );
        final outgoingProvider = outgoingStockRequestsProvider(
          status: listStatus,
          search: search,
        );
        void reload() => isIncoming
            ? ref.invalidate(incomingProvider)
            : ref.invalidate(outgoingProvider);
        void loadMore() => isIncoming
            ? ref.read(incomingProvider.notifier).loadMore()
            : ref.read(outgoingProvider.notifier).loadMore();

        // Phones: an inbox by what happens next (Needs you, Waiting, Done),
        // each request on its own page with its actions pinned to the bottom.
        if (compact) {
          return OrdersPhoneInbox(
            shopAvailable: shopAvailable,
            newOnline: newOnline,
            search: search,
          );
        }

        // Desktop: toolbar + request table + detail pane. The mobile shell on
        // a tablet (it names the page in its own app bar) keeps the card
        // list below.
        if (showTitle) {
          return OrdersDesktopView(
            direction: direction,
            onDirection: (v) => picked.value = v,
            shopAvailable: shopAvailable,
            newOnline: newOnline,
            incomingCount: incomingRequestsAsync.value?.length,
            outgoingCount: outgoingRequestsAsync.value?.length,
            toReceiveCount: toReceiveAsync?.value?.length,
            orderStatus: orderStatus,
            onStatusChanged: onStatusChanged,
            onRefresh: reload,
            requestsAsync: requestsAsync,
            branchAsync: branchAsync,
            status: listStatus,
            onLoadMore: loadMore,
            onRetryRequests: reload,
            onRetryBranch: () => ref.invalidate(activeBranchProvider),
          );
        }

        final hPad = compact ? 16.0 : 32.0;
        final vPad = compact ? 20.0 : 36.0;

        return Stack(
          children: [
            ColoredBox(
              color: OmTokens.canvas,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: OmTokens.maxContentWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(hPad, vPad, hPad, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _OmHeader(
                              showTitle: showTitle,
                              showStatus: !isOnline && !isToReceive,
                              compact: compact,
                              orderStatus: orderStatus,
                              onStatusChanged: onStatusChanged,
                            ),
                            SizedBox(height: compact ? 16 : 22),
                            OmSegmented<OmDirection>(
                              value: direction,
                              large: true,
                              onChanged: (v) => picked.value = v,
                              options: [
                                OmSegOption(
                                  value: OmDirection.incoming,
                                  label: l10n.incomingOrdersIncoming,
                                  icon: Icons.move_to_inbox_outlined,
                                ),
                                OmSegOption(
                                  value: OmDirection.outgoing,
                                  label: l10n.incomingOrdersOutgoing,
                                  icon: Icons.outbox_outlined,
                                ),
                                OmSegOption(
                                  value: OmDirection.toReceive,
                                  label: toReceiveCount > 0
                                      ? '${l10n.incomingOrdersToReceive} · ${pagedCountLabel(toReceiveCount)}'
                                      : l10n.incomingOrdersToReceive,
                                  icon: Icons.local_shipping_outlined,
                                ),
                                if (shopAvailable)
                                  OmSegOption(
                                    value: OmDirection.online,
                                    label: newOnline > 0
                                        ? '${l10n.onlineOrdersTab} · $newOnline'
                                        : l10n.onlineOrdersTab,
                                    icon: Icons.storefront_outlined,
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: isOnline
                            ? OnlineOrdersView(
                                padding: EdgeInsets.fromLTRB(
                                  hPad,
                                  compact ? 16 : 22,
                                  hPad,
                                  80,
                                ),
                              )
                            : _buildBody(
                                l10n: l10n,
                                ref: ref,
                                requestsAsync: requestsAsync,
                                branchAsync: branchAsync,
                                direction: direction,
                                status: listStatus,
                                onLoadMore: loadMore,
                                onRetry: reload,
                                compact: compact,
                                hPad: hPad,
                                loadMoreGate: loadMoreGate,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: BulkActionBar(),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBody({
    required FlipperAppLocalizations l10n,
    required WidgetRef ref,
    required AsyncValue<List<InventoryRequest>> requestsAsync,
    required AsyncValue<Branch?> branchAsync,
    required OmDirection direction,
    required String status,
    required VoidCallback onLoadMore,
    required VoidCallback onRetry,
    required bool compact,
    required double hPad,
    required ObjectRef<bool> loadMoreGate,
  }) {
    return requestsAsync.when(
      data: (requests) {
        return branchAsync.when(
          data: (currentBranch) {
            if (currentBranch == null) {
              return _OmErrorState(
                title: l10n.incomingOrdersBranchNotFound,
                message: l10n.incomingOrdersBranchLoadFailed,
                onRetry: () => ref.refresh(activeBranchProvider),
              );
            }

            final isIncoming = direction == OmDirection.incoming;
            final isPending = status == RequestStatus.pending;
            final sectionTitle = ordersListTitle(l10n, direction);

            final listPadding = EdgeInsets.fromLTRB(
              hPad,
              compact ? 16 : 22,
              hPad,
              80,
            );

            Widget header() => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isPending) ...[
                  _OmStatCard(count: requests.length),
                  SizedBox(height: compact ? 16 : 22),
                ],
                Text(
                  sectionTitle,
                  style: OmTokens.text(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.01 * 15,
                  ),
                ),
                const SizedBox(height: 12),
              ],
            );

            return NotificationListener<ScrollNotification>(
              onNotification: (scrollInfo) {
                final atEnd =
                    scrollInfo.metrics.pixels >=
                    scrollInfo.metrics.maxScrollExtent - 40;
                if (atEnd) {
                  if (!loadMoreGate.value) {
                    loadMoreGate.value = true;
                    onLoadMore();
                  }
                } else {
                  loadMoreGate.value = false;
                }
                return false;
              },
              child: requests.isEmpty
                  ? ListView(
                      padding: listPadding,
                      children: [
                        header(),
                        _OmEmptyState(
                          title: ordersEmptyTitle(l10n, direction, status),
                          message: ordersEmptyMessage(l10n, direction),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: listPadding,
                      itemCount: requests.length + 1,
                      itemBuilder: (context, i) {
                        if (i == 0) return header();
                        final index = i - 1;
                        final request = requests[index];
                        return Padding(
                          key: ValueKey(request.id),
                          padding: EdgeInsets.only(
                            bottom: index == requests.length - 1 ? 0 : 12,
                          ),
                          child: RequestCard(
                            request: request,
                            incomingBranch: currentBranch,
                            isIncoming: isIncoming,
                          ),
                        );
                      },
                    ),
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => _OmErrorState(
            title: l10n.incomingOrdersErrorLoadingBranch,
            message: err.toString(),
            onRetry: () => ref.refresh(activeBranchProvider),
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => _OmErrorState(
        title: l10n.incomingOrdersErrorLoadingRequests,
        message: err.toString(),
        onRetry: onRetry,
      ),
    );
  }
}

class _OmHeader extends StatelessWidget {
  const _OmHeader({
    required this.compact,
    required this.orderStatus,
    required this.onStatusChanged,
    this.showTitle = true,
    this.showStatus = true,
  });

  final bool showTitle;

  /// False on the Online tab: Pending/Approved is for stock requests.
  final bool showStatus;
  final bool compact;
  final OrderStatus orderStatus;
  final ValueChanged<OrderStatus> onStatusChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final title = Text(
      l10n.incomingOrdersTitle,
      style: OmTokens.text(
        fontSize: compact ? 22 : 28,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.02 * (compact ? 22 : 28),
      ),
    );
    final subtitle = Text(
      l10n.incomingOrdersSubtitle,
      style: OmTokens.text(
        fontSize: 14.5,
        fontWeight: FontWeight.w400,
        color: OmTokens.muted,
      ),
    );
    // Four options: scroll sideways rather than overflow a narrow phone.
    final statusSeg = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: OmSegmented<OrderStatus>(
        value: orderStatus,
        onChanged: onStatusChanged,
        options: [
          OmSegOption(
            value: OrderStatus.pending,
            label: l10n.incomingOrdersStatusPending,
            icon: Icons.check_circle_outline,
          ),
          OmSegOption(
            value: OrderStatus.approved,
            label: l10n.approved,
            icon: Icons.check_circle_outline,
          ),
          OmSegOption(
            value: OrderStatus.inTransit,
            label: l10n.incomingOrdersStatusInTransit,
            icon: Icons.local_shipping_outlined,
          ),
          OmSegOption(
            value: OrderStatus.fulfilled,
            label: l10n.incomingOrdersStatusFulfilled,
            icon: Icons.inventory_2_outlined,
          ),
        ],
      ),
    );

    if (!showTitle) return showStatus ? statusSeg : const SizedBox.shrink();
    if (!showStatus) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [title, const SizedBox(height: 6), subtitle],
      );
    }

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          title,
          const SizedBox(height: 6),
          subtitle,
          const SizedBox(height: 12),
          statusSeg,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 6), subtitle],
          ),
        ),
        const SizedBox(width: 24),
        statusSeg,
      ],
    );
  }
}

class _OmStatCard extends StatelessWidget {
  const _OmStatCard({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
      decoration: BoxDecoration(
        color: OmTokens.surface,
        borderRadius: BorderRadius.circular(OmTokens.radiusLg),
        border: Border.all(color: OmTokens.line),
        boxShadow: OmTokens.shadowSm,
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: OmTokens.accentWash,
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(
              Icons.move_to_inbox_outlined,
              color: OmTokens.accentStrong,
              size: 24,
            ),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$count',
                style: OmTokens.text(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                context.flipperL10n.incomingOrdersPendingRequests,
                style: OmTokens.text(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: OmTokens.muted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OmEmptyState extends StatelessWidget {
  const _OmEmptyState({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 54),
      decoration: BoxDecoration(
        color: OmTokens.surface2,
        borderRadius: BorderRadius.circular(OmTokens.radiusLg),
        border: Border.all(color: OmTokens.line2, width: 1.5),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: OmTokens.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: OmTokens.line),
            ),
            child: const Icon(
              Icons.move_to_inbox_outlined,
              size: 28,
              color: OmTokens.faint,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: OmTokens.text(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: OmTokens.text(fontSize: 14, color: OmTokens.muted),
          ),
        ],
      ),
    );
  }
}

class _OmErrorState extends StatelessWidget {
  const _OmErrorState({
    required this.title,
    required this.message,
    required this.onRetry,
  });

  final String title;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: OmTokens.redWash,
                borderRadius: BorderRadius.circular(OmTokens.radiusSm),
              ),
              child: const Icon(
                Icons.error_outline,
                size: 32,
                color: OmTokens.red,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: OmTokens.text(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: OmTokens.text(
                fontSize: 12,
                color: OmTokens.muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            TextButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(context.flipperL10n.incomingOrdersTryAgain),
              style: TextButton.styleFrom(
                foregroundColor: OmTokens.accentStrong,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
