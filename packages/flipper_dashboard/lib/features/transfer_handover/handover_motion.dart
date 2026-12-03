import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flutter/material.dart';

/// Motion shared by the handover screens. Every piece is still under
/// [MposMotion.reducedMotion].

/// Rises and fades [child] in once, [delay] after it first builds. Used to
/// let text follow a check pop, and to bring list cards in one after another.
class HandoverRiseIn extends StatefulWidget {
  const HandoverRiseIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
  });

  final Widget child;
  final Duration delay;

  /// The delay for the [index]th card of a list: a short cascade, capped so
  /// a long list never makes anyone wait.
  static Duration stagger(int index) =>
      Duration(milliseconds: 45 * index.clamp(0, 6));

  @override
  State<HandoverRiseIn> createState() => _HandoverRiseInState();
}

class _HandoverRiseInState extends State<HandoverRiseIn>
    with SingleTickerProviderStateMixin {
  // The delay is the start of one animation, not a timer: nothing is left
  // pending if the widget goes, and a settle waits for the whole of it.
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.delay + MposMotion.receiptIn,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _controller,
    curve: Interval(
      widget.delay.inMicroseconds /
          (widget.delay + MposMotion.receiptIn).inMicroseconds,
      1,
      curve: MposMotion.decelerate,
    ),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MposMotion.reducedMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.12),
          end: Offset.zero,
        ).animate(_curve),
        child: widget.child,
      ),
    );
  }
}

/// A count that rolls: up when it grows, down when it shrinks, so a tap on
/// − or + is felt in the number itself.
class HandoverRollingNumber extends StatefulWidget {
  const HandoverRollingNumber(
    this.value, {
    super.key,
    required this.style,
    this.textAlign = TextAlign.center,
  });

  final int value;
  final TextStyle style;
  final TextAlign textAlign;

  @override
  State<HandoverRollingNumber> createState() => _HandoverRollingNumberState();
}

class _HandoverRollingNumberState extends State<HandoverRollingNumber> {
  bool _up = true;

  @override
  void didUpdateWidget(HandoverRollingNumber old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _up = widget.value > old.value;
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(
      '${widget.value}',
      key: ValueKey<int>(widget.value),
      textAlign: widget.textAlign,
      style: widget.style,
    );
    if (MposMotion.reducedMotion(context)) return text;
    return ClipRect(
      child: HandoverSwap(
        duration: const Duration(milliseconds: 240),
        // Rolling up: the old number leaves upward, the new one comes from
        // below. Down is the mirror.
        offset: _up ? 0.7 : -0.7,
        child: text,
      ),
    );
  }
}

/// Swaps its keyed [child] without a muddy cross-fade: the old one is gone
/// in the first half, the new one arrives in the second, sliding by
/// [offset] heights (0 = fade only) and growing slightly from [fromScale].
/// For things that must read clearly at every frame, like a QR code.
class HandoverSwap extends StatelessWidget {
  const HandoverSwap({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 320),
    this.offset = 0,
    this.fromScale = 1,
  });

  final Widget child;
  final Duration duration;
  final double offset;
  final double fromScale;

  @override
  Widget build(BuildContext context) {
    if (MposMotion.reducedMotion(context)) return child;
    final incomingKey = child.key;
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: const Interval(0.45, 1, curve: Curves.easeOutCubic),
      switchOutCurve: const Interval(0.5, 1, curve: Curves.easeIn),
      transitionBuilder: (child, animation) {
        final incoming = child.key == incomingKey;
        Widget moved = child;
        if (offset != 0) {
          moved = SlideTransition(
            position: Tween<Offset>(
              begin: Offset(0, incoming ? offset : -offset),
              end: Offset.zero,
            ).animate(animation),
            child: moved,
          );
        }
        if (fromScale != 1) {
          moved = ScaleTransition(
            scale: Tween<double>(
              begin: incoming ? fromScale : 1,
              end: 1,
            ).animate(animation),
            child: moved,
          );
        }
        return FadeTransition(opacity: animation, child: moved);
      },
      child: child,
    );
  }
}
