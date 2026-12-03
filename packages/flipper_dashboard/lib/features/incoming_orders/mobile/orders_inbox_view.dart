import 'package:flipper_dashboard/checkout.dart' show OrderStatus;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_detail.dart';
import 'package:flipper_dashboard/features/incoming_orders/screens/incoming_orders_screen.dart'
    show OmDirection;
import 'package:flipper_dashboard/features/incoming_orders/widgets/bulk_action_bar.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/online_orders_view.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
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
    final status = request.status ?? RequestStatus.pending;
    return status == RequestStatus.pending ||
            status == RequestStatus.partiallyApproved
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

/// The Orders page on a phone: a task inbox. What needs this branch comes
/// first; everything else follows by day. A row opens the request on its own
/// page, with its actions pinned to the bottom.
class OrdersInboxView extends ConsumerWidget {
  const OrdersInboxView({
    super.key,
    required this.direction,
    required this.onDirection,
    required this.shopAvailable,
    required this.newOnline,
    required this.incomingCount,
    required this.outgoingCount,
    required this.orderStatus,
    required this.onStatusChanged,
    required this.requestsAsync,
    required this.branchAsync,
    required this.status,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onRetryBranch,
  });

  final OmDirection direction;
  final ValueChanged<OmDirection> onDirection;
  final bool shopAvailable;
  final int newOnline;
  final int? incomingCount;
  final int? outgoingCount;
  final OrderStatus orderStatus;
  final ValueChanged<OrderStatus> onStatusChanged;
  final AsyncValue<List<InventoryRequest>> requestsAsync;
  final AsyncValue<Branch?> branchAsync;
  final String status;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final VoidCallback onRetryBranch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOnline = direction == OmDirection.online;
    final l10n = context.flipperL10n;

    return ColoredBox(
      color: MposTokens.bg,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: _DirectionTabs(
                      value: direction,
                      onChanged: onDirection,
                      tabs: [
                        (
                          OmDirection.incoming,
                          l10n.incomingOrdersIncoming,
                          null,
                        ),
                        (
                          OmDirection.outgoing,
                          l10n.incomingOrdersOutgoing,
                          null,
                        ),
                        if (shopAvailable)
                          (
                            OmDirection.online,
                            l10n.onlineOrdersTab,
                            newOnline > 0 ? newOnline : null,
                          ),
                      ],
                    ),
                  ),
                  if (!isOnline)
                    _StatusFilter(
                      value: orderStatus,
                      onChanged: onStatusChanged,
                    ),
                  Expanded(
                    child: isOnline
                        ? const OnlineOrdersView(
                            padding: EdgeInsets.fromLTRB(16, 16, 16, 32),
                          )
                        : _InboxList(
                            requestsAsync: requestsAsync,
                            branchAsync: branchAsync,
                            isIncoming: direction == OmDirection.incoming,
                            status: status,
                            onLoadMore: onLoadMore,
                            onRefresh: onRefresh,
                            onRetryBranch: onRetryBranch,
                          ),
                  ),
                ],
              ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: BulkActionBar(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Incoming / Outgoing / Online as one segmented control.
class _DirectionTabs extends StatelessWidget {
  const _DirectionTabs({
    required this.value,
    required this.onChanged,
    required this.tabs,
  });

  final OmDirection value;
  final ValueChanged<OmDirection> onChanged;
  final List<(OmDirection, String, int?)> tabs;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: PosTokens.surface2,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (final (tab, label, badge) in tabs)
            Expanded(
              child: _Segment(
                label: label,
                badge: badge,
                selected: tab == value,
                onTap: () {
                  if (tab == value) return;
                  HapticFeedback.selectionClick();
                  onChanged(tab);
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? badge;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: selected ? PosTokens.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            boxShadow: selected
                ? const [
                    BoxShadow(
                      color: Color(0x140F172A),
                      blurRadius: 6,
                      offset: Offset(0, 1),
                    ),
                  ]
                : const [],
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? PosTokens.ink1 : PosTokens.ink3,
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: PosTokens.blue,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$badge',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      fontFeatures: kTabular,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Pending · Approved · In transit · Fulfilled, as chips that scroll
/// sideways on a narrow phone.
class _StatusFilter extends StatelessWidget {
  const _StatusFilter({required this.value, required this.onChanged});

  final OrderStatus value;
  final ValueChanged<OrderStatus> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final options = [
      (OrderStatus.pending, l10n.incomingOrdersStatusPending),
      (OrderStatus.approved, l10n.approved),
      (OrderStatus.inTransit, l10n.incomingOrdersStatusInTransit),
      (OrderStatus.fulfilled, l10n.incomingOrdersStatusFulfilled),
    ];
    return SizedBox(
      height: 56,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        itemCount: options.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final (option, label) = options[i];
          final selected = option == value;
          return Semantics(
            selected: selected,
            button: true,
            child: GestureDetector(
              onTap: () {
                if (selected) return;
                HapticFeedback.selectionClick();
                onChanged(option);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? PosTokens.ink1 : PosTokens.surface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: selected ? PosTokens.ink1 : PosTokens.line,
                  ),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : PosTokens.ink2,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _InboxList extends ConsumerStatefulWidget {
  const _InboxList({
    required this.requestsAsync,
    required this.branchAsync,
    required this.isIncoming,
    required this.status,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onRetryBranch,
  });

  final AsyncValue<List<InventoryRequest>> requestsAsync;
  final AsyncValue<Branch?> branchAsync;
  final bool isIncoming;
  final String status;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final VoidCallback onRetryBranch;

  @override
  ConsumerState<_InboxList> createState() => _InboxListState();
}

class _InboxListState extends ConsumerState<_InboxList> {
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
    // Keep showing the last list while a filter change reloads.
    final requests = widget.requestsAsync.value;
    final branch = widget.branchAsync.value;

    if (widget.requestsAsync.hasError && requests == null) {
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
    if (requests == null || branch == null) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: MposSkeletonList(rows: 5, rowHeight: 92),
      );
    }

    final now = DateTime.now();
    final needsYou = <InventoryRequest>[];
    final rest = <InventoryRequest>[];
    for (final r in requests) {
      (ordersNextStep(l10n, r, isIncoming: widget.isIncoming) != null
              ? needsYou
              : rest)
          .add(r);
    }

    final children = <Widget>[];
    void addRows(List<InventoryRequest> list) {
      for (final r in list) {
        children
          ..add(
            _InboxRow(
              key: ValueKey(r.id),
              request: r,
              activeBranch: branch,
              isIncoming: widget.isIncoming,
              now: now,
            ),
          )
          ..add(const SizedBox(height: 10));
      }
    }

    if (needsYou.isNotEmpty) {
      children.add(
        _GroupLabel(l10n.ordersInboxNeedsYou, count: needsYou.length),
      );
      addRows(needsYou);
    }
    String? lastDay;
    for (final r in rest) {
      final day = _dayLabel(l10n, r.createdAt, now);
      if (day != lastDay) {
        if (children.isNotEmpty) children.add(const SizedBox(height: 6));
        children.add(_GroupLabel(day));
        lastDay = day;
      }
      addRows([r]);
    }

    return RefreshIndicator(
      color: PosTokens.blue,
      onRefresh: () async => widget.onRefresh(),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: requests.isEmpty
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                children: [_InboxEmpty(status: widget.status)],
              )
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                // Room for the bulk-approve bar when rows are selected.
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                children: children,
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
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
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

/// One request: the other branch, what is in it, its state and, when this
/// branch is the next to act, what to do.
class _InboxRow extends ConsumerWidget {
  const _InboxRow({
    super.key,
    required this.request,
    required this.activeBranch,
    required this.isIncoming,
    required this.now,
  });

  final InventoryRequest request;
  final Branch activeBranch;
  final bool isIncoming;
  final DateTime now;

  void _open(BuildContext context) {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OrdersInboxDetailScreen(
          initial: request,
          activeBranch: activeBranch,
          isIncoming: isIncoming,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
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
            padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
            child: Row(
              children: [
                if (selecting && selectable)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected ? PosTokens.blue : PosTokens.ink4,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: PersonAvatar(initials: _initials(other), size: 42),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              other,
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
                        '${requestReference(request)} · '
                        '${l10n.deliveryItemsSummary(lines, units)}',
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
                          if (next != null) ...[
                            const Spacer(),
                            Text(
                              next,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: PosTokens.blue,
                              ),
                            ),
                            const Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: PosTokens.blue,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (next == null)
                  const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      color: PosTokens.ink4,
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

String _initials(String name) {
  final words = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && w != '—')
      .toList();
  if (words.isEmpty) return '·';
  final first = words.first.characters.first;
  final second = words.length > 1 ? words[1].characters.first : '';
  return (first + second).toUpperCase();
}

class _InboxEmpty extends StatelessWidget {
  const _InboxEmpty({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Padding(
      padding: const EdgeInsets.only(top: 56),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
              color: PosTokens.blueTint,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.inbox_outlined,
              size: 34,
              color: PosTokens.blue,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            l10n.incomingOrdersNoRequests(status),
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
            l10n.incomingOrdersNothingToShow,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
          ),
        ],
      ),
    );
  }
}
