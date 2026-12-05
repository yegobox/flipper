import 'package:flipper_web/modules/accounting/widgets/lazy_row_scroller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A header of [header] px over [count] rows of [rowHeight] px, built lazily.
/// The row at [target] carries [rowKey].
Future<LazyRowScroller> _pumpList(
  WidgetTester tester, {
  required ScrollController controller,
  required GlobalKey rowKey,
  required double rowHeight,
  int count = 2000,
  int? target,
  double header = 260,
  bool Function()? isAlive,
}) async {
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final scroller = LazyRowScroller(
    controller: controller,
    rowKey: rowKey,
    headerHeight: header,
    firstGuessRowHeight: 46,
    isAlive: isAlive ?? () => true,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          controller: controller,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: header)),
            SliverList.builder(
              itemCount: count,
              itemBuilder: (context, i) {
                scroller.lastBuilt = i;
                return SizedBox(
                  key: i == target ? rowKey : null,
                  height: rowHeight,
                  child: Text('Row $i'),
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
  return scroller;
}

void main() {
  testWidgets('reaches a row far down a list of very tall rows', (
    tester,
  ) async {
    // Long wrapped memos make rows taller than any fixed cap: an estimate
    // held under 400px stops hundreds of thousands of pixels short.
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final rowKey = GlobalKey();
    final scroller = await _pumpList(
      tester,
      controller: controller,
      rowKey: rowKey,
      rowHeight: 600,
      target: 1500,
    );

    scroller.scrollTo(1500);
    for (var i = 0; i < 12; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Row 1500'), findsOneWidget);
    final rect = tester.getRect(find.text('Row 1500'));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.top, lessThanOrEqualTo(900));
  });

  testWidgets('a retry whose jump leaves the offset unchanged still gets a '
      'frame, and the tries stay bounded', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    // No row carries the key, and the first jump lands where the list
    // already is (offset 0), so nothing else asks for a frame.
    final scroller = await _pumpList(
      tester,
      controller: controller,
      rowKey: GlobalKey(),
      rowHeight: 46,
      header: 160,
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Called outside a frame, as a listener would: the first try must not
    // wait for one either.
    scroller.scrollTo(0);
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(controller.offset, 0);
    expect(tester.binding.hasScheduledFrame, isTrue);

    var frames = 0;
    while (tester.binding.hasScheduledFrame && frames < 50) {
      await tester.pump();
      frames++;
    }
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(frames, lessThan(20));
  });

  testWidgets('stops as soon as its owner says the request is stale', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var alive = true;
    final scroller = await _pumpList(
      tester,
      controller: controller,
      rowKey: GlobalKey(),
      rowHeight: 46,
      target: 1500,
      isAlive: () => alive,
    );

    alive = false;
    scroller.scrollTo(1500);
    await tester.pump();
    await tester.pump();

    expect(controller.offset, 0);
  });
}
