import 'dart:async';

import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_motion.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_nfc.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_tap_rings.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';

/// The driver shows this to the receiving branch: a QR and the same 6 digits,
/// both changing every 30 s. On an Android phone with NFC on, the phone also
/// answers a tap with the same payload while this screen is open
/// ([HandoverNfcCard]). When the receiver accepts this assignment (the
/// transfer gains a `handoverAt` after `driverAssignedAt`, over the cloud or
/// phone to phone) it turns into a confirmation, and this phone records the
/// driver's side.
class HandoverScreen extends ConsumerStatefulWidget {
  const HandoverScreen({super.key, required this.requestId, this.clock});

  final String requestId;

  /// Test seam for the time the code is derived from.
  final DateTime Function()? clock;

  @override
  ConsumerState<HandoverScreen> createState() => _HandoverScreenState();
}

class _HandoverScreenState extends ConsumerState<HandoverScreen>
    with TransferDriverLogic, WidgetsBindingObserver {
  @override
  DatabaseSyncInterface get transferStore =>
      ref.read(branchServicesProvider).strategy;

  Timer? _tick;
  late final HandoverNfcCard _card = ref.read(handoverNfcCardProvider);
  bool _tapReady = false;

  /// The payload the card has taken, and the one being handed to it now.
  String? _tapPayload;
  String? _tapSending;
  bool _delivered = false;

  /// The driver's acknowledgement: written, being written, or failed (and
  /// offered again).
  bool _acked = false;
  bool _acking = false;
  bool _ackFailed = false;

  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _syncTap();
      setState(() {});
    });
    // Hand the code over as soon as the request is on the device, then on
    // every tick (a new code, or a retry after the card did not take one).
    ref.listenManual(
      driverDeliveryProvider((
        driver: ref.read(handoverUserIdProvider),
        id: widget.requestId,
      )),
      (_, _) => _syncTap(),
      fireImmediately: true,
    );
    _checkTap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // NFC may have been switched on in settings meanwhile.
    if (state == AppLifecycleState.resumed) _checkTap();
  }

  Future<void> _checkTap() async {
    final ready = await _card.ready();
    if (!mounted || ready == _tapReady) return;
    setState(() {
      _tapReady = ready;
      _tapPayload = null;
    });
    _syncTap();
  }

  /// Keeps the card answering with the current code, and only until it
  /// changes, so a phone left in a pocket never hands out an old one.
  ///
  /// Runs from the tick and when the card becomes ready, never from build.
  /// A code the card did not take is handed over again on the next tick.
  Future<void> _syncTap() async {
    if (!_tapReady || _delivered) return;
    final uid = ref.read(handoverUserIdProvider);
    final request = ref
        .read(driverDeliveryProvider((driver: uid, id: widget.requestId)))
        .value;
    if (request == null || transferHandedOver(request)) return;
    final now = _now();
    final payload = handoverPayload(request, now);
    if (payload == null || payload == _tapPayload || payload == _tapSending) {
      return;
    }
    _tapSending = payload;
    final validUntil = now.add(Duration(seconds: handoverSecondsLeft(now) + 2));
    final taken = await _card.show(payload, validUntil);
    if (!mounted || _tapSending != payload) return;
    _tapSending = null;
    if (taken) _tapPayload = payload;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    unawaited(_card.clear());
    super.dispose();
  }

  void _onDelivered(InventoryRequest request) {
    if (_delivered) return;
    _delivered = true;
    _tick?.cancel();
    unawaited(_card.clear());
    HapticFeedback.heavyImpact();
    unawaited(_acknowledge(request.id));
  }

  /// The driver's own record. The confirmation shows either way; a failed
  /// write is offered again instead of being dropped.
  Future<void> _acknowledge(String requestId) async {
    if (_acked || _acking) return;
    setState(() {
      _acking = true;
      _ackFailed = false;
    });
    var ok = false;
    try {
      await confirmDeliveredByDriver(requestId);
      ok = true;
    } catch (e) {
      talker.warning('Driver acknowledgement for $requestId failed: $e');
    }
    if (!mounted) return;
    setState(() {
      _acking = false;
      _acked = ok;
      _ackFailed = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final uid = ref.watch(handoverUserIdProvider);
    final request = ref
        .watch(driverDeliveryProvider((driver: uid, id: widget.requestId)))
        .value;
    final to = request == null
        ? null
        : request.branch?.name ??
              ref.watch(transferBranchNameProvider(request.subBranchId));

    // Only a handover of this assignment: an earlier dispatch's must not
    // complete a new one.
    final delivered = request != null && transferHandedOver(request);
    final now = _now();
    if (delivered) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _onDelivered(request),
      );
    }

    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: l10n.deliveryHandOver,
        subtitle: to,
        backIcon: Icons.close_rounded,
      ),
      body: AnimatedSwitcher(
        duration: MposMotion.receiptIn,
        switchInCurve: MposMotion.decelerate,
        child: request == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
            : delivered
            ? _Delivered(key: const ValueKey('delivered'), request: request)
            : _ShowCode(
                key: const ValueKey('code'),
                request: request,
                to: to ?? '—',
                now: now,
                tap: _tapReady,
              ),
      ),
      bottomNavigationBar: delivered
          ? HandoverFooter(
              children: [
                if (_ackFailed) ...[
                  Text(
                    l10n.handoverAckFailed,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: PosTokens.ink3,
                    ),
                  ),
                  HandoverSecondaryButton(
                    label: l10n.retry,
                    onPressed: () => _acknowledge(request.id),
                  ),
                ],
                HandoverPrimaryButton(
                  label: l10n.done,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            )
          : null,
    );
  }
}

class _ShowCode extends StatelessWidget {
  const _ShowCode({
    super.key,
    required this.request,
    required this.to,
    required this.now,
    this.tap = false,
  });

  final InventoryRequest request;
  final String to;
  final DateTime now;

  /// This phone also answers a tap.
  final bool tap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final payload = handoverPayload(request, now);
    final secret = request.handoverSecret;
    if (payload == null || secret == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            l10n.handoverUnavailable,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, color: PosTokens.ink3),
          ),
        ),
      );
    }
    final code = handoverCode(secret, now);
    final left = handoverSecondsLeft(now);
    final stepSeconds = handoverStep.inSeconds;

    return LayoutBuilder(
      builder: (context, c) {
        final qrSize = (c.maxWidth - 32 - 56).clamp(180.0, 260.0);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 32),
          child: Column(
            children: [
              Text(
                l10n.handoverShowTo(to),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: PosTokens.ink1,
                  letterSpacing: -0.4,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.handoverShowHint,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
              ),
              const SizedBox(height: 24),
              MposCard(
                padding: const EdgeInsets.fromLTRB(28, 28, 28, 22),
                child: Column(
                  children: [
                    // A new code every step: the old one clears before the
                    // new one settles, so a scan never meets a blend of two.
                    // Each QR paints once into its own layer: while they
                    // fade and scale, frames reuse it instead of re-running
                    // the QR painter on the main thread.
                    HandoverSwap(
                      fromScale: 0.94,
                      child: RepaintBoundary(
                        key: ValueKey(payload),
                        child: QrImageView(
                          data: payload,
                          size: qrSize,
                          padding: EdgeInsets.zero,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: PosTokens.ink1,
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: PosTokens.ink1,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    HandoverSwap(
                      offset: 0.5,
                      child: Text(
                        '${code.substring(0, 3)} ${code.substring(3)}',
                        key: ValueKey(code),
                        semanticsLabel: code.split('').join(' '),
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          color: PosTokens.ink1,
                          letterSpacing: 4,
                          fontFeatures: kTabular,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    // How long this code has left: a small draining ring.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox.square(
                          dimension: 16,
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(end: left / stepSeconds),
                            duration: const Duration(milliseconds: 900),
                            builder: (context, value, _) =>
                                CircularProgressIndicator(
                                  value: value,
                                  strokeWidth: 2.4,
                                  backgroundColor: PosTokens.line,
                                  // Amber for the last seconds: a scan now
                                  // may meet the next code.
                                  color: left <= 5
                                      ? MposTokens.warnAmber
                                      : PosTokens.blue,
                                ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          l10n.handoverCodeChangesIn(left),
                          style: const TextStyle(
                            fontSize: 13,
                            color: PosTokens.ink3,
                            fontFeatures: kTabular,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (tap) ...[
                const SizedBox(height: 18),
                HandoverTapHint(text: l10n.handoverNfcHint),
              ],
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: PosTokens.ink3,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      l10n.handoverWaitingForReceiver,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: PosTokens.ink3,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Delivered extends ConsumerWidget {
  const _Delivered({super.key, required this.request});

  final InventoryRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final to =
        request.branch?.name ??
        ref.watch(transferBranchNameProvider(request.subBranchId)) ??
        '—';
    final at = request.handoverAt?.toLocal();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 56, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const SizedBox(width: double.infinity),
          const HandoverCheckBadge(),
          const SizedBox(height: 20),
          HandoverRiseIn(
            delay: const Duration(milliseconds: 160),
            child: Text(
              l10n.handoverDoneTitle,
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
            delay: const Duration(milliseconds: 230),
            child: Text(
              at == null
                  ? to
                  : l10n.handoverDoneSubtitle(to, DateFormat.Hm().format(at)),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
            ),
          ),
        ],
      ),
    );
  }
}
