import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Scrolls a lazily built list (a `SliverList.builder` of rows with no fixed
/// height) to one row.
///
/// The row does not exist until the list is near it, so [scrollTo] jumps to an
/// estimate, then re-estimates from the rows that were actually built (their
/// last index and where the viewport ended) until the row exists, and finally
/// centres it with [Scrollable.ensureVisible]. Tries are capped, so a row that
/// is not in the list gives up instead of looping.
class LazyRowScroller {
  LazyRowScroller({
    required this.controller,
    required this.rowKey,
    required this.headerHeight,
    required this.firstGuessRowHeight,
    required this.isAlive,
  });

  final ScrollController controller;

  /// The key the list puts on the target row.
  final GlobalKey rowKey;

  /// Height of everything above the first row.
  final double headerHeight;
  final double firstGuessRowHeight;

  /// False once the owning state is disposed.
  final bool Function() isAlive;

  /// Set by the list's `itemBuilder` to the index it built last.
  int lastBuilt = 0;

  static const _maxTries = 8;

  void scrollTo(int index) => _attempt(index, firstGuessRowHeight, 0);

  void _attempt(int index, double rowHeight, int tries) {
    // A post-frame callback does not ask for a frame, and a jump to the
    // current offset changes nothing that would: ask for one, or the try
    // waits for unrelated input. Mid-build this is a no-op; that frame's
    // end runs the callback.
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isAlive()) return;
      final rowContext = rowKey.currentContext;
      if (rowContext != null) {
        Scrollable.ensureVisible(
          rowContext,
          alignment: 0.3,
          duration: const Duration(milliseconds: 200),
        );
        return;
      }
      if (!controller.hasClients || tries >= _maxTries) return;

      var height = rowHeight;
      if (tries > 0 && lastBuilt > 0) {
        final bottom =
            controller.offset + controller.position.viewportDimension;
        // Measured: the rows built so far filled this much, however tall
        // a wrapped memo made them. No upper cap, or tall rows never arrive.
        height = math.max(10.0, (bottom - headerHeight) / (lastBuilt + 1));
      }
      final target = (headerHeight + index * height - 160).clamp(
        0.0,
        controller.position.maxScrollExtent,
      );
      controller.jumpTo(target);
      _attempt(index, height, tries + 1);
    });
  }
}
