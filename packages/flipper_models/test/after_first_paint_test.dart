// afterFirstPaint with a real (test) binding: the store observer registers
// after the frame that shows the seeded rows, not after a guessed delay, and
// a window that produces no frame never holds it back for long.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/after_first_paint_test.dart

import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('waits for the next frame, however long it takes', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox());

    var done = false;
    afterFirstPaint(maxWait: const Duration(seconds: 10)).then((_) {
      done = true;
    });

    // Time passes with no frame: still waiting (a fixed delay would not be).
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(done, isFalse);

    await tester.pump();
    expect(done, isTrue);
  });

  testWidgets('gives up after maxWait when no frame comes', (tester) async {
    var done = false;
    afterFirstPaint(maxWait: const Duration(seconds: 2)).then((_) {
      done = true;
    });

    await tester.binding.delayed(const Duration(seconds: 1));
    expect(done, isFalse);
    await tester.binding.delayed(const Duration(seconds: 2));
    expect(done, isTrue);
  });
}
