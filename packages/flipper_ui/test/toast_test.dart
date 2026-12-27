import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_ui/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/toast_test.dart

void main() {
  testWidgets('a toast replaces the one on screen and has its own 5 seconds',
      (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }),
    ));

    showToast(page, 'First');
    await tester.pump(const Duration(seconds: 3));
    showToast(page, 'Second', tone: FlipperMessageTone.error);
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.byType(FlipperMessageCard), findsOneWidget);

    // The first one's time is up; the second stays.
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Second'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(FlipperMessageCard), findsNothing);
  });

  testWidgets('two in the same frame leave only the second', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }),
    ));
    showToast(page, 'First');
    showToast(page, 'Second');
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.byType(FlipperMessageCard), findsNothing);
  });

  testWidgets('its close button closes it', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }),
    ));
    showToast(page, 'Saved');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    expect(find.text('Saved'), findsNothing);
  });
}
