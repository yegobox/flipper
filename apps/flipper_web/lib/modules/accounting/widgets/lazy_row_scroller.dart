import 'dart:math' as math;

import 'package:flutter/rendering.dart';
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
      // Where row [from] starts; the estimate steps on from there.
      var start = headerHeight;
      var from = 0;
      if (tries > 0 && lastBuilt > 0) {
        final bottom =
            controller.offset + controller.position.viewportDimension;
        // Measured: the rows built so far filled this much, however tall
        // a wrapped memo made them. No upper cap, or tall rows never arrive.
        height = math.max(10.0, (bottom - headerHeight) / (lastBuilt + 1));
      } else if (tries > 0) {
        // Only row 0 is built: it is taller than the screen and its cache,
        // so an average has nothing to go on and the jump would repeat.
        // Step on from its measured bottom instead.
        final firstBottom = _firstRowBottom();
        if (firstBottom != null) {
          start = firstBottom;
          from = 1;
        }
      }
      final target = (start + (index - from) * height - 160).clamp(
        0.0,
        controller.position.maxScrollExtent,
      );
      controller.jumpTo(target);
      _attempt(index, height, tries + 1);
    });
  }

  /// The bottom of row 0 as a scroll offset, when row 0 is built. Measured
  /// through the viewport, as [Scrollable.ensureVisible] does.
  double? _firstRowBottom() {
    RenderSliverMultiBoxAdaptor? list;
    void visit(RenderObject child) {
      if (list != null) return;
      if (child is RenderSliverMultiBoxAdaptor) {
        list = child;
      } else {
        child.visitChildren(visit);
      }
    }

    controller.position.context.storageContext
        .findRenderObject()
        ?.visitChildren(visit);
    final rows = list;
    final row = rows?.firstChild;
    if (rows == null || row == null || rows.indexOf(row) != 0) return null;
    final viewport = RenderAbstractViewport.of(row);
    return viewport.getOffsetToReveal(row, 0).offset + row.size.height;
  }
}
