import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_motion.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_screen.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_section_label.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_states.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';

int _units(InventoryRequest r) => (r.transactionItems ?? const []).fold(
  0,
  (sum, line) => sum + (line.quantityApproved ?? 0),
);

int _lines(InventoryRequest r) => (r.transactionItems ?? const [])
    .where((line) => (line.quantityApproved ?? 0) > 0)
    .length;

/// The driver's list: what to pick up, what is on the way, what was delivered
/// today.
class DriverDeliveriesScreen extends ConsumerWidget {
  const DriverDeliveriesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final uid = ref.watch(handoverUserIdProvider);
    final async = ref.watch(driverDeliveriesProvider(uid));

    final now = DateTime.now();
    final list = async.value ?? const <InventoryRequest>[];
    final active = list
        .where((r) => deliveryStage(r) != DeliveryStage.delivered)
        .toList();
    final doneToday = list.where((r) {
      if (deliveryStage(r) != DeliveryStage.delivered) return false;
      final at = (r.handoverAt ?? r.receivedAt)?.toLocal();
      return at != null && now.difference(at).inHours < 24;
    }).toList();

    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: l10n.myDeliveriesTitle,
        subtitle: async.hasValue
            ? l10n.myDeliveriesActiveCount(active.length)
            : null,
      ),
      body: async.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(16),
          child: MposSkeletonList(rows: 3, rowHeight: 112),
        ),
        error: (_, __) => MposErrorState(
          onRetry: () => ref.invalidate(driverDeliveriesProvider(uid)),
        ),
        data: (_) => RefreshIndicator(
          onRefresh: () async => ref.invalidate(driverDeliveriesProvider(uid)),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              if (active.isEmpty && doneToday.isEmpty)
                const _EmptyDeliveries()
              else ...[
                if (active.isNotEmpty) ...[
                  MposSectionLabel(l10n.myDeliveriesActive),
                  const SizedBox(height: 10),
                  for (final (i, r) in active.indexed) ...[
                    HandoverRiseIn(
                      key: ValueKey('active-${r.id}'),
                      delay: HandoverRiseIn.stagger(i),
                      child: _DeliveryCard(request: r),
                    ),
                    const SizedBox(height: 12),
                  ],
                ],
                if (doneToday.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  MposSectionLabel(l10n.myDeliveriesDoneToday),
                  const SizedBox(height: 10),
                  for (final (i, r) in doneToday.indexed) ...[
                    HandoverRiseIn(
                      key: ValueKey('done-${r.id}'),
                      delay: HandoverRiseIn.stagger(active.length + i),
                      child: _DeliveryCard(request: r),
                    ),
                    const SizedBox(height: 12),
                  ],
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyDeliveries extends StatelessWidget {
  const _EmptyDeliveries();

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Padding(
      padding: const EdgeInsets.only(top: 48),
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
              Icons.local_shipping_outlined,
              size: 34,
              color: PosTokens.blue,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            l10n.myDeliveriesEmptyTitle,
            style: const TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: PosTokens.ink1,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            l10n.myDeliveriesEmptyBody,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
          ),
        ],
      ),
    );
  }
}

class _DeliveryCard extends ConsumerWidget {
  const _DeliveryCard({required this.request});

  final InventoryRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final to =
        request.branch?.name ??
        ref.watch(transferBranchNameProvider(request.subBranchId)) ??
        '—';
    final from =
        ref.watch(transferBranchNameProvider(request.mainBranchId)) ?? '—';
    final stage = deliveryStage(request);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(MposTokens.radiusLg),
        onTap: () {
          HapticFeedback.selectionClick();
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DeliveryDetailScreen(requestId: request.id),
            ),
          );
        },
        child: MposCard(
          padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      to,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: PosTokens.ink1,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.receiveFrom(from),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: PosTokens.ink3,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        DeliveryStagePill(stage: stage),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            l10n.deliveryItemsSummary(
                              _lines(request),
                              _units(request),
                            ),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              color: PosTokens.ink3,
                              fontFeatures: kTabular,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: PosTokens.ink4),
            ],
          ),
        ),
      ),
    );
  }
}

/// One delivery: where it goes, what is in it, and the next step (start the
/// trip, then hand over).
class DeliveryDetailScreen extends ConsumerStatefulWidget {
  const DeliveryDetailScreen({super.key, required this.requestId});

  final String requestId;

  @override
  ConsumerState<DeliveryDetailScreen> createState() =>
      _DeliveryDetailScreenState();
}

class _DeliveryDetailScreenState extends ConsumerState<DeliveryDetailScreen>
    with TransferDriverLogic {
  @override
  DatabaseSyncInterface get transferStore =>
      ref.read(branchServicesProvider).strategy;

  bool _busy = false;

  Future<void> _start() async {
    setState(() => _busy = true);
    try {
      await startDelivery(widget.requestId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _handOver() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => HandoverScreen(requestId: widget.requestId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final uid = ref.watch(handoverUserIdProvider);
    final async = ref.watch(
      driverDeliveryProvider((driver: uid, id: widget.requestId)),
    );
    final request = async.value;
    final to = request == null
        ? null
        : request.branch?.name ??
              ref.watch(transferBranchNameProvider(request.subBranchId));
    final from = request == null
        ? null
        : ref.watch(transferBranchNameProvider(request.mainBranchId));
    final stage = request == null ? null : deliveryStage(request);

    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: l10n.deliveryDetailTitle,
        subtitle: to,
        trailing: stage == null ? null : DeliveryStagePill(stage: stage),
      ),
      body: request == null
          ? (async.isLoading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: MposSkeletonList(rows: 2, rowHeight: 140),
                  )
                : Center(
                    child: Text(
                      l10n.deliveryNotFound,
                      style: const TextStyle(color: PosTokens.ink3),
                    ),
                  ))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                MposCard(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MposSectionLabel(l10n.deliverTo),
                      const SizedBox(height: 8),
                      Text(
                        to ?? '—',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: PosTokens.ink1,
                          letterSpacing: -0.5,
                          height: 1.1,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        l10n.receiveFrom(from ?? '—'),
                        style: const TextStyle(
                          fontSize: 14,
                          color: PosTokens.ink3,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Divider(height: 1, color: PosTokens.line),
                      const SizedBox(height: 14),
                      _Fact(
                        icon: Icons.inventory_2_outlined,
                        text: l10n.deliveryItemsSummary(
                          _lines(request),
                          _units(request),
                        ),
                      ),
                      if (currentPickupAt(request) case final pickedUp?) ...[
                        const SizedBox(height: 10),
                        _Fact(
                          icon: Icons.schedule_rounded,
                          text: l10n.deliveryPickedUpAt(
                            DateFormat.Hm().format(pickedUp.toLocal()),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                MposSectionLabel(l10n.deliveryItems),
                const SizedBox(height: 10),
                MposCard(
                  child: Column(
                    children: [
                      for (final (i, line)
                          in (request.transactionItems ??
                                  const <TransactionItem>[])
                              .where((l) => (l.quantityApproved ?? 0) > 0)
                              .indexed) ...[
                        if (i > 0)
                          const Divider(
                            height: 1,
                            indent: 18,
                            color: PosTokens.line,
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  line.name,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: PosTokens.ink1,
                                  ),
                                ),
                              ),
                              Text(
                                '× ${line.quantityApproved ?? 0}',
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: PosTokens.ink2,
                                  fontFeatures: kTabular,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
      bottomNavigationBar: request == null
          ? null
          : HandoverFooter(
              children: [
                switch (stage!) {
                  DeliveryStage.readyToPickUp => HandoverPrimaryButton(
                    label: l10n.deliveryStart,
                    icon: Icons.local_shipping_outlined,
                    busy: _busy,
                    onPressed: _start,
                  ),
                  DeliveryStage.onTheWay => HandoverPrimaryButton(
                    label: l10n.deliveryHandOver,
                    icon: Icons.qr_code_2_rounded,
                    onPressed: _handOver,
                  ),
                  DeliveryStage.delivered => HandoverSecondaryButton(
                    label: l10n.done,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                },
              ],
            ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: PosTokens.ink3),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 14,
              color: PosTokens.ink2,
              fontFeatures: kTabular,
            ),
          ),
        ),
      ],
    );
  }
}
