import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flutter/material.dart';

/// Soft concentric rings around a contactless mark: "hold the phones
/// together". They breathe slowly while waiting and quicken, in brand blue,
/// while a phone is being read ([active]). Static with reduced motion.
class HandoverTapRings extends StatefulWidget {
  const HandoverTapRings({super.key, this.size = 44, this.active = false});

  final double size;
  final bool active;

  @override
  State<HandoverTapRings> createState() => _HandoverTapRingsState();
}

class _HandoverTapRingsState extends State<HandoverTapRings>
    with SingleTickerProviderStateMixin {
  static const Duration _idle = Duration(milliseconds: 2200);
  static const Duration _busy = Duration(milliseconds: 900);

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: _idle,
  );
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MposMotion.reducedMotion(context);
    _sync();
  }

  @override
  void didUpdateWidget(HandoverTapRings old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) _sync();
  }

  void _sync() {
    if (_still) {
      _pulse
        ..stop()
        ..value = 0.6;
      return;
    }
    _pulse.duration = widget.active ? _busy : _idle;
    _pulse.repeat();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.active ? PosTokens.blue : PosTokens.ink3;
    return SizedBox.square(
      dimension: widget.size,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _RingsPainter(animation: _pulse, color: color),
          child: Center(
            child: Icon(
              Icons.contactless_rounded,
              size: widget.size * 0.42,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter({required this.animation, required this.color})
    : super(repaint: animation);

  final Animation<double> animation;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.shortestSide / 2;
    final minR = maxR * 0.42;
    const rings = 3;
    for (var i = 0; i < rings; i++) {
      final t = (animation.value + i / rings) % 1.0;
      final r = minR + (maxR - minR) * t;
      final alpha = (1 - t) * 0.45;
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = color.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.color != color;
}

/// A quiet row: rings and one line saying the tap works too.
class HandoverTapHint extends StatelessWidget {
  const HandoverTapHint({super.key, required this.text, this.active = false});

  final String text;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.fromLTRB(10, 8, 16, 8),
      decoration: BoxDecoration(
        color: active ? PosTokens.blueTint : PosTokens.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: active ? PosTokens.blue : PosTokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HandoverTapRings(size: 36, active: active),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: active ? PosTokens.blue : PosTokens.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
