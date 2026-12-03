import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_detail.dart';
import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/bulk_action_bar.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/online_orders_view.dart';
import 'package:flipper_dashboard/stockApprovalMixin.dart'
    show isApprovableRequestStatus;
import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart'
    show kTabular;
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_section_label.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_states.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/selection_provider.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

/// What this branch has to do next on [request], if anything: approve what
/// another branch asked for, or receive what is on its way here.
String? ordersNextStep(
  FlipperAppLocalizations l10n,
  InventoryRequest request, {
  required bool isIncoming,
}) {
  if (isIncoming) {
    // In production still counts: the sender approves when it is ready.
    return isApprovableRequestStatus(request.status)
        ? l10n.incomingOrdersApprove
        : null;
  }
  return isTransferInTransit(request) ? l10n.transferReceive : null;
}

/// Lines and units on [request]: what was approved once anything was, else
/// what was asked for.
(int lines, int units) ordersInboxSize(InventoryRequest request) {
  final items = request.transactionItems ?? const <TransactionItem>[];
  final approved = items.fold<int>(
    0,
    (sum, i) => sum + (i.quantityApproved ?? 0),
  );
  if (approved > 0) {
    return (items.where((i) => (i.quantityApproved ?? 0) > 0).length, approved);
  }
  final requested = items.fold<int>(
    0,
    (sum, i) => sum + (i.quantityRequested ?? i.qty.toInt()),
  );
  return (items.length, requested);
}

/// The phone inbox's tabs: by what happens next, not by direction.
enum OrdersInboxTab { needsYou, waiting, done, online }

/// A stock request and which side of it this branch is on. [isIncoming]: the
/// other branch asked this one for stock (it leaves here).
class OrdersInboxEntry {
  const OrdersInboxEntry(this.request, {required this.isIncoming});

  final InventoryRequest request;
  final bool isIncoming;
}

/// Every request this branch is part of, sorted by who acts next.
class OrdersInboxBuckets {
  const OrdersInboxBuckets({
    this.toApprove = const [],
    this.toReceive = const [],
    this.waiting = const [],
    this.done = const [],
  });

  /// Asked of this branch, not (fully) sent yet.
  final List<OrdersInboxEntry> toApprove;

  /// On its way here.
  final List<OrdersInboxEntry> toReceive;

  /// The other branch is next: to approve what this one asked for, or to
  /// receive what this one sent.
  final List<OrdersInboxEntry> waiting;

  /// Nothing left to do: received, rejected or voided.
  final List<OrdersInboxEntry> done;

  int get needsYouCount => toApprove.length + toReceive.length;
}

/// Sorts this branch's requests into [OrdersInboxBuckets].
///
/// - [incomingOpen]: asked of this branch and still open (pending,
///   processing, partly sent).
/// - [incomingInTransit]: sent by this branch, not yet received.
/// - [outgoingOpen]: asked by this branch and still open, including what is
///   on its way here.
/// - [incomingAll] / [outgoingAll]: everything, for Done. Rows already in an
///   open bucket are left out.
OrdersInboxBuckets sortOrdersInbox({
  required List<InventoryRequest> incomingOpen,
  required List<InventoryRequest> incomingInTransit,
  required List<InventoryRequest> outgoingOpen,
  List<InventoryRequest> incomingAll = const [],
  List<InventoryRequest> outgoingAll = const [],
}) {
  final toApprove = <OrdersInboxEntry>[];
  final toReceive = <OrdersInboxEntry>[];
  final waiting = <OrdersInboxEntry>[];
  final open = <String>{};

  for (final r in incomingOpen) {
    if (!open.add(r.id)) continue;
    (isApprovableRequestStatus(r.status) ? toApprove : waiting).add(
      OrdersInboxEntry(r, isIncoming: true),
    );
  }
  for (final r in incomingInTransit) {
    if (!open.add(r.id)) continue;
    waiting.add(OrdersInboxEntry(r, isIncoming: true));
  }
  for (final r in outgoingOpen) {
    if (!open.add(r.id)) continue;
    (isTransferInTransit(r) ? toReceive : waiting).add(
      OrdersInboxEntry(r, isIncoming: false),
    );
  }

  final done = <OrdersInboxEntry>[];
  final seen = <String>{...open};
  void addDone(InventoryRequest r, {required bool isIncoming}) {
    if (!seen.add(r.id)) return;
    final status = r.status ?? RequestStatus.pending;
    final stillOpen =
        status == RequestStatus.pending ||
        status == RequestStatus.processing ||
        status == RequestStatus.partiallyApproved ||
        isTransferInTransit(r);
    if (!stillOpen) done.add(OrdersInboxEntry(r, isIncoming: isIncoming));
  }

  for (final r in incomingAll) {
    addDone(r, isIncoming: true);
  }
  for (final r in outgoingAll) {
    addDone(r, isIncoming: false);
  }

  int newestFirst(OrdersInboxEntry a, OrdersInboxEntry b) {
    final at = a.request.createdAt;
    final bt = b.request.createdAt;
    if (at == null || bt == null) return at == null ? 1 : -1;
    return bt.compareTo(at);
  }

  return OrdersInboxBuckets(
    toApprove: toApprove..sort(newestFirst),
    toReceive: toReceive..sort(newestFirst),
    waiting: waiting..sort(newestFirst),
    done: done..sort(newestFirst),
  );
}

/// The Orders page on a phone. Tabs follow what happens next (Needs you,
/// Waiting, Done) rather than which way the stock goes; each row says that
/// instead ("To Kimironko", "From Remera"). A row opens the request on its
/// own page, with its actions pinned to the bottom.
class OrdersInboxView extends StatelessWidget {
  const OrdersInboxView({
    super.key,
    required this.tab,
    required this.onTab,
    required this.shopAvailable,
    required this.newOnline,
    required this.buckets,
    required this.branchAsync,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onRetryBranch,
    this.onRequestStock,
  });

  final OrdersInboxTab tab;
  final ValueChanged<OrdersInboxTab> onTab;
  final bool shopAvailable;
  final int newOnline;

  /// Done is empty until its tab is opened.
  final AsyncValue<OrdersInboxBuckets> buckets;
  final AsyncValue<Branch?> branchAsync;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final VoidCallback onRetryBranch;

  /// Starts a stock request to another branch; no button when null.
  final VoidCallback? onRequestStock;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final counts = buckets.value;

    return ColoredBox(
      color: MposTokens.bg,
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _InboxTabs(
                value: tab,
                onChanged: onTab,
                tabs: [
                  _TabSpec(
                    OrdersInboxTab.needsYou,
                    l10n.ordersInboxNeedsYou,
                    count: counts?.needsYouCount,
                    loud: true,
                  ),
                  _TabSpec(
                    OrdersInboxTab.waiting,
                    l10n.ordersTabWaiting,
                    count: counts?.waiting.length,
                  ),
                  _TabSpec(OrdersInboxTab.done, l10n.ordersTabDone),
                  if (shopAvailable)
                    _TabSpec(
                      OrdersInboxTab.online,
                      l10n.onlineOrdersTab,
                      count: newOnline,
                      loud: true,
                    ),
                ],
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: tab == OrdersInboxTab.online
                        ? const OnlineOrdersView(
                            padding: EdgeInsets.fromLTRB(16, 16, 16, 32),
                          )
                        : _InboxList(
                            key: ValueKey(tab),
                            tab: tab,
                            buckets: buckets,
                            branchAsync: branchAsync,
                            onLoadMore: onLoadMore,
                            onRefresh: onRefresh,
                            onRetryBranch: onRetryBranch,
                          ),
                  ),
                ),
              ),
            ],
          ),
          if (onRequestStock != null && tab != OrdersInboxTab.online)
            Positioned(
              right: 16,
              bottom: 16,
              child: SafeArea(
                child: _RequestStockButton(onPressed: onRequestStock!),
              ),
            ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: BulkActionBar(),
          ),
        ],
      ),
    );
  }
}

/// Brand-blue "Request stock", out of the way while rows are selected (the
/// bulk bar takes the bottom then).
class _RequestStockButton extends ConsumerWidget {
  const _RequestStockButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selecting = ref.watch(
      selectionProvider.select((ids) => ids.isNotEmpty),
    );
    if (selecting) return const SizedBox.shrink();
    return Material(
      color: PosTokens.blue,
      shape: const StadiumBorder(),
      elevation: 3,
      shadowColor: const Color(0x552563EB),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 22, 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.add_rounded, color: Colors.white, size: 22),
              const SizedBox(width: 6),
              Text(
                context.flipperL10n.requestStockAction,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabSpec {
  const _TabSpec(this.tab, this.label, {this.count, this.loud = false});

  final OrdersInboxTab tab;
  final String label;
  final int? count;

  /// Blue badge (something to do) rather than a quiet grey one.
  final bool loud;
}

/// The tab strip under the app bar: each tab as wide as its label, spread
/// across the width (scrolling sideways on a very narrow phone), with a blue
/// underline on the open one.
class _InboxTabs extends StatelessWidget {
  const _InboxTabs({
    required this.value,
    required this.onChanged,
    required this.tabs,
  });

  final OrdersInboxTab value;
  final ValueChanged<OrdersInboxTab> onChanged;
  final List<_TabSpec> tabs;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: PosTokens.surface,
        border: Border(bottom: BorderSide(color: PosTokens.line)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: (constraints.maxWidth - 12).clamp(0, double.infinity),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (final spec in tabs)
                  _Tab(
                    spec: spec,
                    selected: spec.tab == value,
                    onTap: () {
                      if (spec.tab == value) return;
                      HapticFeedback.selectionClick();
                      onChanged(spec.tab);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.spec, required this.selected, required this.onTap});

  final _TabSpec spec;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final count = spec.count ?? 0;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 50,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 160),
                        // Merged, so the tab keeps the app's font family.
                        style: DefaultTextStyle.of(context).style.merge(
                          TextStyle(
                            fontSize: 14.5,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: selected ? PosTokens.blue : PosTokens.ink3,
                            letterSpacing: -0.1,
                          ),
                        ),
                        child: Text(spec.label, maxLines: 1),
                      ),
                      if (count > 0) ...[
                        const SizedBox(width: 6),
                        _CountBadge(count: count, loud: spec.loud),
                      ],
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 6,
                right: 6,
                bottom: 0,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  height: 3,
                  decoration: BoxDecoration(
                    color: selected ? PosTokens.blue : Colors.transparent,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(3),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count, required this.loud});

  final int count;
  final bool loud;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: loud ? PosTokens.blue : PosTokens.blueTint,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: loud ? Colors.white : PosTokens.blue,
          fontFeatures: kTabular,
        ),
      ),
    );
  }
}

class _InboxList extends StatefulWidget {
  const _InboxList({
    super.key,
    required this.tab,
    required this.buckets,
    required this.branchAsync,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onRetryBranch,
  });

  final OrdersInboxTab tab;
  final AsyncValue<OrdersInboxBuckets> buckets;
  final AsyncValue<Branch?> branchAsync;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final VoidCallback onRetryBranch;

  @override
  State<_InboxList> createState() => _InboxListState();
}

class _InboxListState extends State<_InboxList> {
  // Once per reach of the bottom, not on every settling notification.
  bool _loadMoreArmed = true;

  bool _onScroll(ScrollNotification n) {
    final atEnd = n.metrics.pixels >= n.metrics.maxScrollExtent - 120;
    if (atEnd && _loadMoreArmed) {
      _loadMoreArmed = false;
      widget.onLoadMore();
    } else if (!atEnd) {
      _loadMoreArmed = true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    // Keep showing the last list while a reload runs.
    final buckets = widget.buckets.value;
    final branch = widget.branchAsync.value;

    if (widget.buckets.hasError && buckets == null) {
      return MposErrorState(
        title: l10n.incomingOrdersErrorLoadingRequests,
        onRetry: widget.onRefresh,
      );
    }
    if (widget.branchAsync.hasError && branch == null) {
      return MposErrorState(
        title: l10n.incomingOrdersErrorLoadingBranch,
        onRetry: widget.onRetryBranch,
      );
    }
    if (buckets == null || branch == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: MposSkeletonList(rows: 5, rowHeight: 92),
      );
    }

    final now = DateTime.now();
    final children = <Widget>[];
    void addRows(List<OrdersInboxEntry> list) {
      for (final e in list) {
        children
          ..add(
            _InboxRow(
              key: ValueKey('${e.isIncoming}-${e.request.id}'),
              entry: e,
              activeBranch: branch,
              now: now,
            ),
          )
          ..add(const SizedBox(height: 10));
      }
    }

    void addByDay(List<OrdersInboxEntry> list) {
      String? lastDay;
      for (final e in list) {
        final day = _dayLabel(l10n, e.request.createdAt, now);
        if (day != lastDay) {
          children.add(_GroupLabel(day));
          lastDay = day;
        }
        addRows([e]);
      }
    }

    switch (widget.tab) {
      case OrdersInboxTab.needsYou:
        if (buckets.toApprove.isNotEmpty) {
          children.add(
            _GroupLabel(l10n.ordersToApprove, count: buckets.toApprove.length),
          );
          addRows(buckets.toApprove);
        }
        if (buckets.toReceive.isNotEmpty) {
          children.add(
            _GroupLabel(l10n.ordersToReceive, count: buckets.toReceive.length),
          );
          addRows(buckets.toReceive);
        }
      case OrdersInboxTab.waiting:
        addByDay(buckets.waiting);
      case OrdersInboxTab.done:
      case OrdersInboxTab.online:
        addByDay(buckets.done);
    }

    return RefreshIndicator(
      color: PosTokens.blue,
      onRefresh: () async => widget.onRefresh(),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // Room for the bulk-approve bar when rows are selected.
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: children.isEmpty
              ? [_InboxEmpty(tab: widget.tab)]
              : children,
        ),
      ),
    );
  }
}

String _dayLabel(FlipperAppLocalizations l10n, DateTime? at, DateTime now) {
  if (at == null) return '—';
  final local = at.toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return l10n.smsReviewToday;
  if (diff == 1) return l10n.smsReviewYesterday;
  return DateFormat(
    day.year == today.year ? 'EEE d MMM' : 'd MMM yyyy',
  ).format(local);
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text, {this.count});

  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Row(
        children: [
          MposSectionLabel(text),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text(
              '$count',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: PosTokens.blue,
                fontFeatures: kTabular,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One request: which way the stock goes and to or from whom, what is in
/// it, and either the step this branch takes next or where it stands.
class _InboxRow extends ConsumerWidget {
  const _InboxRow({
    super.key,
    required this.entry,
    required this.activeBranch,
    required this.now,
  });

  final OrdersInboxEntry entry;
  final Branch activeBranch;
  final DateTime now;

  void _open(BuildContext context) {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OrdersInboxDetailScreen(
          initial: entry.request,
          activeBranch: activeBranch,
          isIncoming: entry.isIncoming,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final request = entry.request;
    final isIncoming = entry.isIncoming;
    final selected = ref.watch(
      selectionProvider.select((ids) => ids.contains(request.id)),
    );
    final selecting = ref.watch(
      selectionProvider.select((ids) => ids.isNotEmpty),
    );
    final other =
        ordersCounterpartName(ref, request, isIncoming: isIncoming) ?? '—';
    final next = ordersNextStep(l10n, request, isIncoming: isIncoming);
    final (lines, units) = ordersInboxSize(request);
    final at = request.createdAt?.toLocal();
    final sameDay =
        at != null &&
        at.year == now.year &&
        at.month == now.month &&
        at.day == now.day;
    final time = at == null
        ? ''
        : DateFormat(sameDay ? 'HH:mm' : 'd MMM').format(at);
    // Only what this branch was asked for can be bulk-approved.
    final selectable = isIncoming && next != null;

    void toggle() {
      HapticFeedback.selectionClick();
      ref.read(selectionProvider.notifier).toggle(request.id);
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(MposTokens.radiusLg),
        onTap: selecting ? (selectable ? toggle : null) : () => _open(context),
        onLongPress: selectable ? toggle : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(MposTokens.radiusLg),
            border: Border.all(
              color: selected ? PosTokens.blue : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: MposCard(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (selecting && selectable)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 26,
                      color: selected ? PosTokens.blue : PosTokens.ink4,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: _DirectionDisc(outbound: isIncoming),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              isIncoming
                                  ? l10n.ordersToBranch(other)
                                  : l10n.receiveFrom(other),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: PosTokens.ink1,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            time,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: PosTokens.ink3,
                              fontFeatures: kTabular,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${l10n.deliveryItemsSummary(lines, units)} · '
                        '${requestReference(request)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: PosTokens.ink3,
                          fontFeatures: kTabular,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Flexible(
                            child: OrdersStatusChip(
                              status: transferDisplayStatus(request),
                            ),
                          ),
                          const Spacer(),
                          if (next != null && !selecting)
                            _NextStepPill(label: next)
                          else if (next == null)
                            const Icon(
                              Icons.chevron_right_rounded,
                              color: PosTokens.ink4,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Which way the stock goes: out to another branch (blue, up-right) or in to
/// this one (green, down-left).
class _DirectionDisc extends StatelessWidget {
  const _DirectionDisc({required this.outbound});

  final bool outbound;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: outbound ? PosTokens.blueTint : OmTokens.greenWash,
        shape: BoxShape.circle,
      ),
      child: Icon(
        outbound ? Icons.north_east_rounded : Icons.south_west_rounded,
        size: 22,
        color: outbound ? PosTokens.blue : PosTokens.gainInk,
      ),
    );
  }
}

/// The step this branch takes next, in brand blue. The whole row opens the
/// request; this says what waits there.
class _NextStepPill extends StatelessWidget {
  const _NextStepPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      padding: const EdgeInsets.only(left: 14, right: 8),
      decoration: BoxDecoration(
        color: PosTokens.blue,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 2),
          const Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: Colors.white,
          ),
        ],
      ),
    );
  }
}

class _InboxEmpty extends StatelessWidget {
  const _InboxEmpty({required this.tab});

  final OrdersInboxTab tab;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final caughtUp = tab == OrdersInboxTab.needsYou;
    final (icon, title, hint) = switch (tab) {
      OrdersInboxTab.needsYou => (
        Icons.check_rounded,
        l10n.ordersAllCaughtUp,
        l10n.ordersAllCaughtUpHint,
      ),
      OrdersInboxTab.waiting => (
        Icons.hourglass_empty_rounded,
        l10n.ordersNothingWaiting,
        l10n.incomingOrdersNothingToShow,
      ),
      OrdersInboxTab.done || OrdersInboxTab.online => (
        Icons.inventory_2_outlined,
        l10n.ordersNothingDone,
        l10n.incomingOrdersNothingToShow,
      ),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 72, 24, 0),
      child: Column(
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: caughtUp ? OmTokens.greenWash : PosTokens.blueTint,
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon,
              size: 36,
              color: caughtUp ? PosTokens.gainInk : PosTokens.blue,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: PosTokens.ink1,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 14,
              height: 1.4,
              color: PosTokens.ink3,
            ),
          ),
        ],
      ),
    );
  }
}
