import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_motion.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

/// The receiver's confirmation: what arrived, what was lost, who brought it.
class TransferReceivedScreen extends ConsumerStatefulWidget {
  const TransferReceivedScreen({
    super.key,
    required this.request,
    required this.result,
    this.proof,
    this.receivedAt,
  });

  final InventoryRequest request;
  final TransferReceiveResult result;
  final TransferHandoverProof? proof;

  /// Test seam; defaults to now.
  final DateTime? receivedAt;

  @override
  ConsumerState<TransferReceivedScreen> createState() =>
      _TransferReceivedScreenState();
}

class _TransferReceivedScreenState extends ConsumerState<TransferReceivedScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _in = AnimationController(
    vsync: this,
    duration: MposMotion.receiptIn,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _in,
    curve: MposMotion.decelerate,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MposMotion.reducedMotion(context)) {
      _in.value = 1;
    } else {
      Future<void>.delayed(MposMotion.receiptDelay, () {
        if (mounted) _in.forward();
      });
    }
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final from =
        ref.watch(transferBranchNameProvider(widget.request.mainBranchId)) ??
        '—';
    final at = (widget.receivedAt ?? DateTime.now()).toLocal();
    final proof = widget.proof;
    final driver = widget.request.driverName?.trim();
    final String deliveredBy;
    if (proof == null) {
      deliveredBy = l10n.receivedNoDriver;
    } else if (proof.isOverride) {
      deliveredBy = l10n.receivedHandoverSkipped(
        driver ?? '',
        proof.overrideReason ?? '',
      );
    } else {
      deliveredBy = driver ?? '';
    }
    // Some lines' stock is not in yet: their claims are saved and the receipt
    // sweep adds them. Not "done" until then, so no green check.
    final pending = widget.result.failedLines > 0;

    return Scaffold(
      backgroundColor: MposTokens.bg,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    const SizedBox(height: 56),
                    if (pending)
                      Container(
                        width: 84,
                        height: 84,
                        decoration: const BoxDecoration(
                          color: MposTokens.warnTint,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.schedule_rounded,
                          size: 44,
                          color: MposTokens.warnAmber,
                        ),
                      )
                    else
                      const HandoverCheckBadge(),
                    const SizedBox(height: 20),
                    HandoverRiseIn(
                      delay: const Duration(milliseconds: 120),
                      child: Text(
                        pending
                            ? l10n.receivedPendingTitle
                            : l10n.receivedTitle,
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: PosTokens.ink1,
                          letterSpacing: -0.4,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    HandoverRiseIn(
                      delay: const Duration(milliseconds: 180),
                      child: Text(
                        l10n.receivedSubtitle(from, DateFormat.Hm().format(at)),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 14,
                          color: PosTokens.ink3,
                        ),
                      ),
                    ),
                    if (pending) ...[
                      const SizedBox(height: 10),
                      Text(
                        l10n.receivedPendingHint,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: MposTokens.warnAmber,
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FadeTransition(
                      opacity: _fade,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.04),
                          end: Offset.zero,
                        ).animate(_fade),
                        child: MposCard(
                          padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                          child: Column(
                            children: [
                              _Row(
                                label: l10n.receivedArrived,
                                value: '${widget.result.receivedUnits}',
                                big: true,
                              ),
                              const Divider(height: 1, color: PosTokens.line),
                              _Row(
                                label: l10n.transfersReportLostInTransit,
                                value: '${widget.result.lostUnits}',
                                warn: widget.result.lostUnits > 0,
                              ),
                              const Divider(height: 1, color: PosTokens.line),
                              _Row(
                                label: l10n.handoverDeliveredBy,
                                value: deliveredBy,
                                verified: proof != null && !proof.isOverride,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            HandoverFooter(
              children: [
                HandoverPrimaryButton(
                  label: l10n.done,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.value,
    this.big = false,
    this.warn = false,
    this.verified = false,
  });

  final String label;
  final String value;
  final bool big;
  final bool warn;
  final bool verified;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: big ? 15 : 14,
              fontWeight: big ? FontWeight.w700 : FontWeight.w500,
              color: big ? PosTokens.ink1 : PosTokens.ink2,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (verified) ...[
                  const Icon(
                    Icons.verified_rounded,
                    size: 17,
                    color: MposTokens.gain,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: big ? 22 : 15,
                      fontWeight: big ? FontWeight.w800 : FontWeight.w600,
                      color: warn ? MposTokens.warnAmber : PosTokens.ink1,
                      fontFeatures: kTabular,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
