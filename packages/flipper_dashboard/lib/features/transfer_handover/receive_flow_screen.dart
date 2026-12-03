import 'dart:async';
import 'dart:math' as math;

import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_motion.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_nfc.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_tap_rings.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_sheets.dart';
import 'package:flipper_dashboard/features/transfer_handover/transfer_received_screen.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';

/// Receive on a phone: confirm the driver (when one carried it), then count
/// what arrived. Replaces the desktop dialog below the phone breakpoint.
class ReceiveFlowScreen extends ConsumerStatefulWidget {
  const ReceiveFlowScreen({
    super.key,
    required this.request,
    this.scans,
    this.clock,
  });

  final InventoryRequest request;

  /// Test seam: scanned strings instead of the camera.
  final Stream<String>? scans;

  /// Test seam for the time codes are checked against.
  final DateTime Function()? clock;

  @override
  ConsumerState<ReceiveFlowScreen> createState() => _ReceiveFlowScreenState();
}

class _ReceiveFlowScreenState extends ConsumerState<ReceiveFlowScreen>
    with StockTransferReceiveLogic {
  TransferHandoverProof? _proof;
  bool _saving = false;

  /// The transfer as last read. Read again when a proof stops holding: the
  /// sender may have assigned another driver, whose code the next scan needs.
  late InventoryRequest _request = widget.request;

  @override
  DatabaseSyncInterface get transferStore =>
      ref.read(branchServicesProvider).strategy;

  bool get _needsDriver => transferNeedsHandover(_request);
  bool get _onCount => !_needsDriver || _proof != null;

  Future<void> _confirm(Map<String, int> arrived) async {
    final l10n = context.flipperL10n;
    setState(() => _saving = true);
    try {
      final userId = ref.read(handoverUserIdProvider);
      final result = await receiveTransfer(
        requestId: _request.id,
        receivedByItemId: arrived,
        userId: userId.isEmpty ? null : userId,
        handover: _proof,
      );
      if (!mounted) return;
      if (!result.didAnything && result.failedLines == 0) {
        showWarningNotification(context, l10n.transferNothingToReceive);
        Navigator.of(context).maybePop();
        return;
      }
      if (result.failedLines > 0) {
        showErrorNotification(context, l10n.transferReceivePartialFailure);
      } else if (!result.rra.succeeded) {
        showWarningNotification(
          context,
          result.rra.message ?? l10n.transferEbmStillFailing,
        );
      }
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => TransferReceivedScreen(
            request: _request,
            result: result,
            proof: _proof,
          ),
        ),
      );
    } on HandoverRequiredException {
      // The proof did not hold up (scanned too long ago, or a new driver was
      // assigned meanwhile): scan the current driver's code again.
      InventoryRequest? fresh;
      try {
        fresh = (await transferStore.requests(
          requestId: _request.id,
        )).firstOrNull;
      } catch (e) {
        talker.warning('Reloading transfer ${_request.id} failed: $e');
      }
      if (mounted) {
        setState(() {
          _proof = null;
          if (fresh != null) _request = fresh;
        });
        showErrorNotification(context, l10n.handoverErrorExpired);
      }
    } catch (e, s) {
      talker.error('Phone receive failed', e, s);
      if (mounted) {
        showErrorNotification(context, l10n.transferReceivePartialFailure);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final from =
        ref.watch(transferBranchNameProvider(_request.mainBranchId)) ?? '—';
    final steps = _needsDriver ? 2 : 1;
    final step = _onCount ? steps : 1;
    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: _onCount ? l10n.receiveCountTitle : l10n.receiveDriverTitle,
        subtitle: steps > 1
            ? l10n.receiveStepOf(step, steps, from)
            : l10n.receiveFrom(from),
        backIcon: Icons.close_rounded,
      ),
      body: AnimatedSwitcher(
        duration: MposMotion.sheetSlide,
        switchInCurve: MposMotion.decelerate,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.06, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: _onCount
            ? _CountStep(
                key: const ValueKey('count'),
                request: _request,
                saving: _saving,
                onConfirm: _confirm,
              )
            : _DriverStep(
                key: const ValueKey('driver'),
                request: _request,
                scans: widget.scans,
                clock: widget.clock,
                onProof: (proof) => setState(() => _proof = proof),
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Step 1: confirm the driver
// ---------------------------------------------------------------------------

class _DriverStep extends ConsumerStatefulWidget {
  const _DriverStep({
    super.key,
    required this.request,
    required this.onProof,
    this.scans,
    this.clock,
  });

  final InventoryRequest request;
  final ValueChanged<TransferHandoverProof> onProof;
  final Stream<String>? scans;
  final DateTime Function()? clock;

  @override
  ConsumerState<_DriverStep> createState() => _DriverStepState();
}

class _DriverStepState extends ConsumerState<_DriverStep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  StreamSubscription<String>? _scanSub;
  MobileScannerController? _camera;
  String? _error;
  bool _verified = false;

  // Tap: read the driver's phone (see handover_nfc.dart).
  late final HandoverNfcReader _reader = ref.read(handoverNfcReaderProvider);
  HandoverNfcMode _tapMode = HandoverNfcMode.off;
  bool _touching = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initTap());
    if (widget.scans != null) {
      _scanSub = widget.scans!.listen((raw) => _check(raw, HandoverMethod.qr));
    } else {
      _camera = MobileScannerController(
        formats: const [BarcodeFormat.qrCode],
        detectionSpeed: DetectionSpeed.noDuplicates,
      );
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _camera?.dispose();
    unawaited(_reader.stop());
    _shake.dispose();
    super.dispose();
  }

  Future<void> _initTap() async {
    final mode = await _reader.mode();
    if (!mounted || _verified) return;
    setState(() => _tapMode = mode);
    if (mode == HandoverNfcMode.background) await _startTap();
  }

  Future<void> _startTap() async {
    final l10n = context.flipperL10n;
    await _reader.start(iosAlert: l10n.handoverNfcIosAlert, onEvent: _onTap);
  }

  void _onTap(HandoverNfcEvent event) {
    if (!mounted || _verified) return;
    switch (event) {
      case HandoverNfcTouched():
        HapticFeedback.selectionClick();
        setState(() => _touching = true);
      case HandoverNfcRead(:final payload):
        setState(() => _touching = false);
        final error = _check(payload, HandoverMethod.nfc);
        // iOS shows its own sheet: end it with the reason, tap again to retry.
        if (error != null && _tapMode == HandoverNfcMode.onDemand) {
          unawaited(_reader.stop(iosError: error));
        }
      case HandoverNfcFailed():
        // Parted too soon: not a wrong code, so it does not count as one.
        setState(() {
          _touching = false;
          _error = context.flipperL10n.handoverNfcReadFailed;
        });
      case HandoverNfcNotReady():
        // The driver's Hand over is closed or stale: holding on longer will
        // not help, reopening it will. Not a wrong code either.
        final error = context.flipperL10n.handoverNfcDriverNotReady;
        setState(() {
          _touching = false;
          _error = error;
        });
        if (_tapMode == HandoverNfcMode.onDemand) {
          unawaited(_reader.stop(iosError: error));
        }
      case HandoverNfcIgnored():
        // A wallet card or another app's tag: say nothing.
        setState(() => _touching = false);
    }
  }

  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  /// Checks a scanned payload or typed code. Null when accepted, else what
  /// to tell the receiver. Wrong codes count against [HandoverAttempts]; after
  /// too many in a row checking pauses, so the digits cannot be guessed.
  String? _check(String raw, String method) {
    if (_verified) return null;
    final l10n = context.flipperL10n;
    final attempts = HandoverAttempts.shared;
    final id = widget.request.id;
    final locked = attempts.lockedFor(id);
    if (locked > 0) {
      setState(() => _error = l10n.handoverErrorTooMany(locked));
      return _error;
    }
    final now = _now();
    final result = verifyHandover(widget.request, raw, now);
    if (result == HandoverCheck.ok) {
      attempts.accepted(id);
      HapticFeedback.heavyImpact();
      setState(() {
        _verified = true;
        _error = null;
      });
      _camera?.stop();
      unawaited(_reader.stop());
      final proof = TransferHandoverProof.verified(
        method: method,
        driverUserId: widget.request.driverUserId!,
        code: raw,
        checkedAt: now,
      );
      Future<void>.delayed(const Duration(milliseconds: 750), () {
        if (mounted) widget.onProof(proof);
      });
      return null;
    }
    attempts.wrong(id);
    HapticFeedback.vibrate();
    _shake.forward(from: 0);
    setState(() {
      _error = switch (result) {
        HandoverCheck.wrongTransfer => l10n.handoverErrorWrongTransfer,
        HandoverCheck.wrongDriver => l10n.handoverErrorWrongDriver,
        HandoverCheck.expired => l10n.handoverErrorExpired,
        _ => l10n.handoverErrorInvalid,
      };
    });
    return _error;
  }

  Future<void> _typeCode() async {
    await showHandoverCodeSheet(
      context,
      driverName: widget.request.driverName ?? '',
      check: (code) => _check(code, HandoverMethod.code),
    );
  }

  Future<void> _skip() async {
    final reason = await showHandoverOverrideSheet(
      context,
      driverName: widget.request.driverName ?? '',
    );
    if (reason == null || !mounted) return;
    final uid = ref.read(handoverUserIdProvider);
    widget.onProof(
      TransferHandoverProof.override(byUserId: uid, reason: reason),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final driver = widget.request.driverName?.trim();
    final firstName = (driver == null || driver.isEmpty)
        ? l10n.handoverTheDriver
        : driver.split(RegExp(r'\s+')).first;
    final canOverride = ref.watch(canOverrideHandoverProvider);

    return LayoutBuilder(
      builder: (context, c) {
        final frame = math.min(c.maxWidth - 32, 340.0);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
          child: Column(
            children: [
              Text(
                l10n.handoverScanTitle(firstName),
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
                l10n.handoverScanHint(firstName),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
              ),
              const SizedBox(height: 22),
              AnimatedBuilder(
                animation: _shake,
                builder: (context, child) {
                  final t = _shake.value;
                  final dx = math.sin(t * math.pi * 6) * 10 * (1 - t);
                  return Transform.translate(
                    offset: Offset(dx, 0),
                    child: child,
                  );
                },
                child: SizedBox.square(
                  dimension: frame,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(color: Color(0xFF0B1220)),
                        if (_camera != null)
                          MobileScanner(
                            controller: _camera,
                            onDetect: (capture) {
                              final raw = capture.barcodes
                                  .map((b) => b.rawValue)
                                  .whereType<String>()
                                  .firstOrNull;
                              if (raw != null) _check(raw, HandoverMethod.qr);
                            },
                            errorBuilder: (context, error) =>
                                _CameraOff(onType: _typeCode),
                          ),
                        CustomPaint(
                          painter: _FramePainter(
                            color: _error != null
                                ? MposTokens.loss
                                : Colors.white,
                          ),
                        ),
                        if (_verified)
                          const ColoredBox(
                            color: Color(0xCC0B1220),
                            child: Center(child: HandoverCheckBadge(size: 96)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _verified
                    ? _DeliveredBy(
                        key: const ValueKey('by'),
                        name: driver ?? '',
                      )
                    : _error != null
                    ? _Notice(key: ValueKey(_error), text: _error!)
                    : const SizedBox(height: 0),
              ),
              const SizedBox(height: 18),
              if (!_verified && _tapMode == HandoverNfcMode.background) ...[
                HandoverTapHint(
                  text: l10n.handoverNfcReceiverHint(firstName),
                  active: _touching,
                ),
                const SizedBox(height: 10),
              ],
              if (!_verified) ...[
                if (_tapMode == HandoverNfcMode.onDemand)
                  _QuietAction(
                    icon: Icons.contactless_rounded,
                    label: l10n.handoverNfcTapPhones,
                    onTap: () => unawaited(_startTap()),
                  ),
                _QuietAction(
                  icon: Icons.dialpad_rounded,
                  label: l10n.handoverTypeCode,
                  onTap: _typeCode,
                ),
                if (canOverride)
                  _QuietAction(
                    icon: Icons.phonelink_erase_rounded,
                    label: l10n.handoverDriverCannot,
                    onTap: _skip,
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Dimmed corners with rounded white brackets marking where the QR goes.
class _FramePainter extends CustomPainter {
  const _FramePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = size.width * 0.14;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - inset * 2,
      size.height - inset * 2,
    );
    final hole = RRect.fromRectAndRadius(rect, const Radius.circular(18));
    final scrim = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(hole)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(scrim, Paint()..color = const Color(0x66000000));

    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    const arm = 28.0;
    const r = 18.0;
    final l = rect.left, t = rect.top, rt = rect.right, b = rect.bottom;
    final corners = [
      Path()
        ..moveTo(l, t + arm)
        ..lineTo(l, t + r)
        ..arcToPoint(Offset(l + r, t), radius: const Radius.circular(r))
        ..lineTo(l + arm, t),
      Path()
        ..moveTo(rt - arm, t)
        ..lineTo(rt - r, t)
        ..arcToPoint(Offset(rt, t + r), radius: const Radius.circular(r))
        ..lineTo(rt, t + arm),
      Path()
        ..moveTo(rt, b - arm)
        ..lineTo(rt, b - r)
        ..arcToPoint(Offset(rt - r, b), radius: const Radius.circular(r))
        ..lineTo(rt - arm, b),
      Path()
        ..moveTo(l + arm, b)
        ..lineTo(l + r, b)
        ..arcToPoint(Offset(l, b - r), radius: const Radius.circular(r))
        ..lineTo(l, b - arm),
    ];
    for (final p in corners) {
      canvas.drawPath(p, pen);
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) => old.color != color;
}

class _CameraOff extends StatelessWidget {
  const _CameraOff({required this.onType});

  final VoidCallback onType;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.no_photography_outlined,
              color: Colors.white70,
              size: 34,
            ),
            const SizedBox(height: 12),
            Text(
              l10n.handoverCameraOff,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 14.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeliveredBy extends StatelessWidget {
  const _DeliveredBy({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final initials = name.trim().isEmpty
        ? '?'
        : name
              .trim()
              .split(RegExp(r'\s+'))
              .take(2)
              .map((p) => p.substring(0, 1).toUpperCase())
              .join();
    return MposCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 16, 12),
      child: Row(
        children: [
          PersonAvatar(initials: initials, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.handoverDeliveredBy,
                  style: const TextStyle(fontSize: 12.5, color: PosTokens.ink3),
                ),
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: PosTokens.ink1,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.verified_rounded, color: MposTokens.gain, size: 22),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: MposTokens.lossTint,
        borderRadius: BorderRadius.circular(MposTokens.radiusMd),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: MposTokens.lossInk,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: MposTokens.lossInk,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuietAction extends StatelessWidget {
  const _QuietAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: PosTokens.blue,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
        ),
      ),
      icon: Icon(icon, size: 19),
      label: Text(label),
    );
  }
}

// ---------------------------------------------------------------------------
// Step 2: count what arrived
// ---------------------------------------------------------------------------

class _CountStep extends StatefulWidget {
  const _CountStep({
    super.key,
    required this.request,
    required this.saving,
    required this.onConfirm,
  });

  final InventoryRequest request;
  final bool saving;
  final ValueChanged<Map<String, int>> onConfirm;

  @override
  State<_CountStep> createState() => _CountStepState();
}

class _CountStepState extends State<_CountStep> {
  late final List<({TransactionItem item, int sent})> _lines = [
    for (final item
        in widget.request.transactionItems ?? const <TransactionItem>[])
      if (transferOutstanding(widget.request, item) > 0)
        (item: item, sent: transferOutstanding(widget.request, item)),
  ];
  late final Map<String, int> _arrived = {
    for (final l in _lines) l.item.id: l.sent,
  };

  int get _sentTotal => _lines.fold(0, (s, l) => s + l.sent);
  int get _arrivedTotal => _arrived.values.fold(0, (s, v) => s + v);

  void _set(String id, int sent, int value) {
    final clamped = value.clamp(0, sent);
    if (clamped == _arrived[id]) return;
    HapticFeedback.selectionClick();
    setState(() => _arrived[id] = clamped);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final lost = _sentTotal - _arrivedTotal;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              MposCard(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.receiveArrivedOf(_arrivedTotal, _sentTotal),
                      key: const ValueKey('arrived-summary'),
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: PosTokens.ink1,
                        letterSpacing: -0.4,
                        fontFeatures: kTabular,
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            layoutBuilder: (current, previous) => Stack(
                              alignment: Alignment.centerLeft,
                              children: [...previous, ?current],
                            ),
                            child: lost > 0
                                ? Text(
                                    l10n.transferReceiveLost(lost),
                                    key: const ValueKey('lost'),
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: MposTokens.warnAmber,
                                    ),
                                  )
                                : Text(
                                    l10n.receiveAllArrivedHint,
                                    key: const ValueKey('all'),
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      color: PosTokens.ink3,
                                    ),
                                  ),
                          ),
                        ),
                        if (lost > 0)
                          TextButton(
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                for (final l in _lines) {
                                  _arrived[l.item.id] = l.sent;
                                }
                              });
                            },
                            style: TextButton.styleFrom(
                              foregroundColor: PosTokens.blue,
                              visualDensity: VisualDensity.compact,
                              textStyle: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                            child: Text(l10n.receiveAllArrived),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              for (final line in _lines) ...[
                _LineCounter(
                  name: line.item.name,
                  sent: line.sent,
                  value: _arrived[line.item.id] ?? 0,
                  onChanged: (v) => _set(line.item.id, line.sent, v),
                ),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
        HandoverFooter(
          children: [
            HandoverPrimaryButton(
              label: _arrivedTotal == 0
                  ? l10n.receiveConfirmNothing
                  : l10n.receiveConfirmItems(_arrivedTotal),
              icon: Icons.check_rounded,
              busy: widget.saving,
              onPressed: _lines.isEmpty
                  ? null
                  : () => widget.onConfirm(Map.of(_arrived)),
            ),
          ],
        ),
      ],
    );
  }
}

/// One line: name, how many were sent, and a big − n + counter.
class _LineCounter extends StatelessWidget {
  const _LineCounter({
    required this.name,
    required this.sent,
    required this.value,
    required this.onChanged,
  });

  final String name;
  final int sent;
  final int value;
  final ValueChanged<int> onChanged;

  Future<void> _type(BuildContext context) async {
    final typed = await showHandoverQuantitySheet(
      context,
      name: name,
      sent: sent,
      initial: value,
    );
    if (typed != null) onChanged(typed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final short = value < sent;
    return MposCard(
      padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: PosTokens.ink1,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  short
                      ? '${l10n.transferReceiveSent(sent)} · ${l10n.receiveLineLost(sent - value)}'
                      : l10n.transferReceiveSent(sent),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: short ? FontWeight.w700 : FontWeight.w400,
                    color: short ? MposTokens.warnAmber : PosTokens.ink3,
                    fontFeatures: kTabular,
                  ),
                ),
              ],
            ),
          ),
          _StepButton(
            icon: Icons.remove_rounded,
            semanticLabel: l10n.receiveLess(name),
            onTap: value > 0 ? () => onChanged(value - 1) : null,
          ),
          GestureDetector(
            onTap: () => _type(context),
            child: SizedBox(
              width: 56,
              child: HandoverRollingNumber(
                value,
                key: ValueKey('count-$name'),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: PosTokens.ink1,
                  fontFeatures: kTabular,
                ),
              ),
            ),
          ),
          _StepButton(
            icon: Icons.add_rounded,
            semanticLabel: l10n.receiveMore(name),
            onTap: value < sent ? () => onChanged(value + 1) : null,
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.onTap,
    required this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 44,
          height: 44,
          margin: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: enabled ? PosTokens.blueTint : PosTokens.surface2,
          ),
          child: Icon(
            icon,
            size: 22,
            color: enabled ? PosTokens.blue : PosTokens.ink4,
          ),
        ),
      ),
    );
  }
}
