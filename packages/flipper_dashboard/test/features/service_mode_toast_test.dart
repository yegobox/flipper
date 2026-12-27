import 'package:flipper_dashboard/features/bar_mode/widgets/bar_toast.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_shared_widgets.dart';
import 'package:flipper_dashboard/features/service_mode_canvas.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/features/service_mode_toast_test.dart
//
// Bar and Hotel had their own dark pill; both show the shared message card now.

void main() {
  Future<void> show(WidgetTester tester, Widget toast) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: Stack(children: [toast])),
    ),
  );

  FlipperMessageCard card(WidgetTester tester) =>
      tester.widget(find.byType(FlipperMessageCard));

  testWidgets('Bar: a card that closes by itself or by its button', (
    tester,
  ) async {
    var done = 0;
    await show(tester, BarToast(message: 'Tab saved', onDone: () => done++));
    expect(card(tester).title, 'Tab saved');
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(done, 1);
    await tester.pump(const Duration(milliseconds: 3300));
    expect(done, 2);
  });

  testWidgets('Hotel: an error does not look like a success', (tester) async {
    var done = 0;
    await show(
      tester,
      HotelToast(
        message: 'Could not check out',
        tone: FlipperMessageTone.error,
        onDone: () => done++,
      ),
    );
    expect(card(tester).tone, FlipperMessageTone.error);
    await tester.pump(const Duration(milliseconds: 2700));
    expect(done, 1);
  });

  testWidgets('a scaled canvas leaves the card at its own size, above the '
      'cards that hold the corner', (tester) async {
    tester.view.physicalSize = const Size(2160, 1368);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => FlipperMessageLayout.reservedHeight.value = 0);
    FlipperMessageLayout.reservedHeight.value = 100;
    const content = Key('content');
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ServiceModeCanvas(
            design: const Size(1440, 912),
            toast: BarToast(message: 'Tab saved', onDone: () {}),
            child: GestureDetector(
              key: content,
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(content)), const Size(1440, 912));
    final rect = tester.getRect(find.byType(FlipperMessageCard));
    expect(rect.left, 16);
    expect(rect.width, 380);
    expect(rect.bottom, 1368 - 20 - 100);
    await tester.tapAt(const Offset(1500, 700));
    expect(taps, 1);
    await tester.pump(const Duration(seconds: 4));
  });
}
