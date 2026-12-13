import 'dart:math' as math;

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/all_apps_sheet.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kAppLauncherTourSeenKey = 'flipper_web.app_launcher_tour_seen.v1';

/// Marks the app-launcher button (desktop top bar or mobile header) for the
/// [AppLauncherTour] above it. Registers with the nearest tour instead of
/// holding a GlobalKey, so two Books screens in one tree (a route transition,
/// a native stack) can never collide; with no tour above, it does nothing.
class AppLauncherTourTarget extends StatefulWidget {
  const AppLauncherTourTarget({super.key, required this.child});

  final Widget child;

  @override
  State<AppLauncherTourTarget> createState() => _AppLauncherTourTargetState();
}

class _AppLauncherTourTargetState extends State<AppLauncherTourTarget> {
  _AppLauncherTourState? _tour;

  @override
  void initState() {
    super.initState();
    _tour = context.findAncestorStateOfType<_AppLauncherTourState>();
    _tour?._target = context;
  }

  @override
  void dispose() {
    if (_tour?._target == context) _tour?._target = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// First-visit walkthrough: dims the page, rings the app-launcher button and
/// tells the user that is where Books and POS are switched. Shown once per
/// browser (a stored flag), never inside the native app, which has its own
/// launcher, and never blocks: Skip or a tap outside the button closes it.
class AppLauncherTour extends StatefulWidget {
  const AppLauncherTour({
    super.key,
    required this.child,
    this.delay = const Duration(milliseconds: 900),
    this.enabled = kIsWeb,
  });

  final Widget child;

  /// Lets the page settle (and the launcher button lay out) before the tour
  /// appears.
  final Duration delay;

  /// Web only. The native app embeds the same Books screen, so off a browser
  /// the tour does nothing at all, not even read the stored flag.
  final bool enabled;

  @override
  State<AppLauncherTour> createState() => _AppLauncherTourState();
}

class _AppLauncherTourState extends State<AppLauncherTour> {
  /// False in the native app: the tour then leaves the tree exactly as it was.
  bool _active = false;
  bool _visible = false;

  /// The launcher button's context, set by [AppLauncherTourTarget].
  BuildContext? _target;

  @override
  void initState() {
    super.initState();
    // Books embedded in the native app sits under an [AppLauncherHost].
    _active =
        widget.enabled &&
        context.getInheritedWidgetOfExactType<AppLauncherHost>() == null;
    if (_active) _maybeShow();
  }

  Future<void> _maybeShow() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(kAppLauncherTourSeenKey) ?? false) return;
      await Future<void>.delayed(widget.delay);
      // No button on screen (another layout, or still loading): try next visit.
      if (!mounted || _target == null || !_target!.mounted) return;
      setState(() => _visible = true);
      // Seen once it is shown: a reload mid-tour does not bring it back.
      await prefs.setBool(kAppLauncherTourSeenKey, true);
    } catch (e) {
      // A tour is a nicety; never let it break the page.
    }
  }

  Future<void> _finish({required bool openLauncher}) async {
    setState(() => _visible = false);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kAppLauncherTourSeenKey, true);
    } catch (_) {}
    if (openLauncher && mounted) AllAppsSheet.open(context);
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return widget.child;
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        if (_visible)
          Positioned.fill(
            child: _TourOverlay(
              target: () => _target,
              onShowMe: () => _finish(openLauncher: true),
              onSkip: () => _finish(openLauncher: false),
            ),
          ),
      ],
    );
  }
}

class _TourOverlay extends StatefulWidget {
  const _TourOverlay({
    required this.target,
    required this.onShowMe,
    required this.onSkip,
  });

  final BuildContext? Function() target;
  final VoidCallback onShowMe;
  final VoidCallback onSkip;

  @override
  State<_TourOverlay> createState() => _TourOverlayState();
}

class _TourOverlayState extends State<_TourOverlay>
    with TickerProviderStateMixin {
  /// The launcher button's rect in this overlay, read after layout. Build
  /// runs before layout, when render boxes still hold the last frame's
  /// positions, so measuring there would leave the spotlight behind after a
  /// resize, a rotation or a desktop/mobile layout switch.
  Rect? _rect;
  bool _remeasureScheduled = false;

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  /// The arrow sketching itself from the card to the button.
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  );

  @override
  void initState() {
    super.initState();
    final reduceMotion = WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;
    if (reduceMotion) {
      _draw.value = 1;
    } else {
      _pulse.repeat();
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        if (mounted) _draw.forward();
      });
    }
  }

  @override
  void dispose() {
    _draw.dispose();
    _pulse.dispose();
    super.dispose();
  }

  Rect? _targetRect() {
    final target = widget.target();
    final mine = context.findRenderObject();
    final box = target != null && target.mounted
        ? target.findRenderObject()
        : null;
    if (box is! RenderBox || !box.attached || mine is! RenderBox) return null;
    final topLeft = mine.globalToLocal(box.localToGlobal(Offset.zero));
    return (topLeft & box.size).inflate(6);
  }

  /// Measures once this frame is laid out and rebuilds only if the button
  /// moved, so a settled tour costs one comparison per build.
  void _scheduleRemeasure() {
    if (_remeasureScheduled) return;
    _remeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _remeasureScheduled = false;
      if (!mounted) return;
      final rect = _targetRect();
      if (rect != _rect) setState(() => _rect = rect);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    // Depending on the size rebuilds this on a resize or rotation; the
    // measure after that frame's layout then follows the button.
    final size = MediaQuery.sizeOf(context);
    _scheduleRemeasure();
    final rect = _rect;
    // Nothing measured yet: our own render box exists only after a frame.
    if (rect == null) return const SizedBox.shrink();

    // 300 wide, narrower on a small phone, so the clamp below never gets a
    // reversed range.
    final cardWidth = math.max(0.0, math.min(300.0, size.width - 24));
    final double left = (rect.center.dx - cardWidth / 2).clamp(
      12.0,
      math.max(12.0, size.width - cardWidth - 12),
    );
    // Room under the button for the arrow to be drawn in.
    final top = rect.bottom + 92;
    final arrowStart = Offset(
      (left + cardWidth * 0.72).clamp(
        left + 24,
        math.max(left + 24, left + cardWidth - 24),
      ),
      top - 6,
    );
    final arrowEnd = Offset(rect.center.dx, rect.bottom + 10);

    return Stack(
      children: [
        // Dim everything but the button. Taps on the dim area dismiss; taps in
        // the hole open the launcher, which is what the tour is teaching.
        Positioned.fill(
          child: GestureDetector(
            key: const Key('app-launcher-tour-scrim'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSkip,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (context, _) => CustomPaint(
                painter: _SpotlightPainter(rect: rect, pulse: _pulse.value),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _draw,
              builder: (context, _) => CustomPaint(
                key: const Key('app-launcher-tour-arrow'),
                painter: _HandArrowPainter(
                  start: arrowStart,
                  end: arrowEnd,
                  progress: Curves.easeInOut.transform(_draw.value),
                ),
              ),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: rect,
          child: GestureDetector(
            key: const Key('app-launcher-tour-target'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onShowMe,
          ),
        ),
        Positioned(
          left: left,
          top: top,
          width: cardWidth,
          child: Material(
            key: const Key('app-launcher-tour-card'),
            color: Colors.white,
            elevation: 12,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.launcherTourTitle,
                    style: const TextStyle(
                      color: Color(0xFF0B1220),
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.launcherTourBody,
                    style: const TextStyle(
                      color: Color(0xFF4A5567),
                      fontSize: 14,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      TextButton(
                        key: const Key('app-launcher-tour-skip'),
                        onPressed: widget.onSkip,
                        child: Text(l10n.launcherTourSkip),
                      ),
                      const Spacer(),
                      FilledButton(
                        key: const Key('app-launcher-tour-show'),
                        onPressed: widget.onShowMe,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                        ),
                        child: Text(l10n.launcherTourShowMe),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SpotlightPainter extends CustomPainter {
  _SpotlightPainter({required this.rect, required this.pulse});

  final Rect rect;
  final double pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final hole = RRect.fromRectAndRadius(rect, const Radius.circular(14));
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(hole);
    canvas.drawPath(
      dim,
      Paint()..color = const Color(0xFF0B1220).withValues(alpha: 0.62),
    );

    final ring = hole.inflate(2 + 8 * pulse);
    canvas.drawRRect(
      ring,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = const Color(0xFF60A5FA).withValues(alpha: 1 - pulse),
    );
    canvas.drawRRect(
      hole,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFF60A5FA),
    );
  }

  @override
  bool shouldRepaint(_SpotlightPainter old) =>
      old.rect != rect || old.pulse != pulse;
}

/// A loose, pen-drawn arrow: a curved stroke that is traced out over time and
/// finished with a two-stroke head, sketched twice with a small offset so it
/// reads as hand-drawn rather than a clean vector line.
class _HandArrowPainter extends CustomPainter {
  _HandArrowPainter({
    required this.start,
    required this.end,
    required this.progress,
  });

  final Offset start;
  final Offset end;
  final double progress;

  Path _curve(Offset a, Offset b, double wobble) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    return Path()
      ..moveTo(a.dx, a.dy)
      ..cubicTo(
        a.dx - 46 + wobble,
        a.dy + dy * 0.15,
        b.dx + dx * 0.1 - 34 - wobble,
        b.dy - dy * 0.35 - 30,
        b.dx,
        b.dy,
      );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = Colors.white;

    Offset? tip;
    Offset? tangent;
    var pass = 0;
    for (final (shift, width, alpha) in const [
      (0.0, 3.2, 1.0),
      (3.0, 1.6, 0.55),
    ]) {
      final path = _curve(
        start + Offset(shift * 0.4, shift * 0.3),
        end + Offset(shift * 0.5, shift * 0.2),
        shift,
      );
      final metric = path.computeMetrics().first;
      final drawn = metric.extractPath(0, metric.length * progress);
      canvas.drawPath(
        drawn,
        pen
          ..strokeWidth = width
          ..color = Colors.white.withValues(alpha: alpha),
      );
      if (pass == 0) {
        final t = metric.getTangentForOffset(metric.length * progress);
        tip = t?.position;
        tangent = t?.vector;
      }
      pass++;
    }

    // The head appears as the line arrives.
    if (progress > 0.92 && tip != null && tangent != null) {
      final headOpacity = ((progress - 0.92) / 0.08).clamp(0.0, 1.0);
      final angle = math.atan2(tangent.dy, tangent.dx);
      pen
        ..strokeWidth = 3.2
        ..color = Colors.white.withValues(alpha: headOpacity);
      for (final spread in const [0.5, -0.62]) {
        final a = angle + math.pi + spread;
        canvas.drawLine(tip, tip + Offset(math.cos(a), math.sin(a)) * 15, pen);
      }
    }
  }

  @override
  bool shouldRepaint(_HandArrowPainter old) =>
      old.progress != progress || old.start != start || old.end != end;
}
