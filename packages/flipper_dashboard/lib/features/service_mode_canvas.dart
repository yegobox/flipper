import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Scales [child] uniformly from the [design] canvas, extended to the window's
/// aspect ratio so the UI fills the whole screen instead of letterboxing on
/// the stage background. The flexible layouts inside take the extra space.
///
/// [toast] stays outside the scaling: it places itself by the window's size
/// and insets and by the height other cards take, all in window pixels.
class ServiceModeCanvas extends StatelessWidget {
  const ServiceModeCanvas({
    super.key,
    required this.design,
    required this.child,
    this.toast,
  });

  final Size design;
  final Widget child;
  final Widget? toast;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = math.min(
        constraints.maxWidth / design.width,
        constraints.maxHeight / design.height,
      );
      if (!scale.isFinite || scale <= 0) return const SizedBox.shrink();
      return Stack(
        fit: StackFit.expand,
        children: [
          FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: constraints.maxWidth / scale,
              height: constraints.maxHeight / scale,
              child: child,
            ),
          ),
          ?toast,
        ],
      );
    },
  );
}
