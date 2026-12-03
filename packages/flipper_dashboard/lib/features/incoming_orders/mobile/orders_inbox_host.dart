import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_view.dart';
import 'package:flipper_dashboard/features/incoming_orders/request_stock/request_stock_flow.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Status filter that lists every request (see `stockRequestStatusClause`).
const _all = 'all';

/// Feeds [OrdersInboxView] from this branch's request streams.
///
/// Needs you and Waiting come from three open lists: asked of this branch,
/// sent by it and on the road, and asked by it. Done reads every request
/// both ways, only while its tab is open.
class OrdersPhoneInbox extends ConsumerStatefulWidget {
  const OrdersPhoneInbox({
    super.key,
    required this.shopAvailable,
    required this.newOnline,
    this.search,
  });

  final bool shopAvailable;
  final int newOnline;
  final String? search;

  @override
  ConsumerState<OrdersPhoneInbox> createState() => _OrdersPhoneInboxState();
}

class _OrdersPhoneInboxState extends ConsumerState<OrdersPhoneInbox> {
  OrdersInboxTab _picked = OrdersInboxTab.needsYou;

  @override
  Widget build(BuildContext context) {
    // The Online tab goes away when the shop does (e.g. the business turned
    // personal); fall back to Needs you instead of showing its orders.
    final tab = !widget.shopAvailable && _picked == OrdersInboxTab.online
        ? OrdersInboxTab.needsYou
        : _picked;
    final search = widget.search;

    final inOpenP = stockRequestsProvider(
      status: RequestStatus.pending,
      search: search,
    );
    final inTransitP = stockRequestsProvider(
      status: RequestStatus.inTransit,
      search: search,
    );
    final outOpenP = outgoingStockRequestsProvider(
      status: RequestStatus.pending,
      search: search,
    );
    final inAllP = stockRequestsProvider(status: _all, search: search);
    final outAllP = outgoingStockRequestsProvider(status: _all, search: search);
    final showDone = tab == OrdersInboxTab.done;

    final sources = <AsyncValue<List<InventoryRequest>>>[
      ref.watch(inOpenP),
      ref.watch(inTransitP),
      ref.watch(outOpenP),
      if (showDone) ref.watch(inAllP),
      if (showDone) ref.watch(outAllP),
    ];
    final branchAsync = ref.watch(activeBranchProvider);

    void refresh() {
      ref
        ..invalidate(inOpenP)
        ..invalidate(inTransitP)
        ..invalidate(outOpenP);
      if (showDone) {
        ref
          ..invalidate(inAllP)
          ..invalidate(outAllP);
      }
    }

    void loadMore() {
      if (showDone) {
        ref.read(inAllP.notifier).loadMore();
        ref.read(outAllP.notifier).loadMore();
      } else {
        ref.read(inOpenP.notifier).loadMore();
        ref.read(inTransitP.notifier).loadMore();
        ref.read(outOpenP.notifier).loadMore();
      }
    }

    return OrdersInboxView(
      tab: tab,
      onTab: (t) => setState(() => _picked = t),
      shopAvailable: widget.shopAvailable,
      newOnline: widget.newOnline,
      buckets: combineOrdersInbox(sources),
      branchAsync: branchAsync,
      onLoadMore: loadMore,
      onRefresh: refresh,
      onRetryBranch: () => ref.invalidate(activeBranchProvider),
      onRequestStock: () async {
        // A sent request waits on the other branch: show it there.
        if (await openRequestStock(context) && mounted) {
          setState(() => _picked = OrdersInboxTab.waiting);
        }
      },
    );
  }
}

/// [sources] in the order [OrdersPhoneInbox] watches them (incoming open,
/// incoming in transit, outgoing open, then optionally incoming all and
/// outgoing all), as one [AsyncValue] of buckets.
///
/// Loading until every list has a value; an error only when a list failed
/// and has nothing to show. A reload keeps the last lists on screen.
@visibleForTesting
AsyncValue<OrdersInboxBuckets> combineOrdersInbox(
  List<AsyncValue<List<InventoryRequest>>> sources,
) {
  for (final s in sources) {
    if (s.hasError && s.value == null) {
      return AsyncValue.error(s.error!, s.stackTrace ?? StackTrace.empty);
    }
  }
  if (sources.any((s) => s.value == null)) return const AsyncValue.loading();
  final v = [for (final s in sources) s.value!];
  return AsyncValue.data(
    sortOrdersInbox(
      incomingOpen: v[0],
      incomingInTransit: v[1],
      outgoingOpen: v[2],
      incomingAll: v.length > 3 ? v[3] : const [],
      outgoingAll: v.length > 4 ? v[4] : const [],
    ),
  );
}
