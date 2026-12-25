import 'package:flipper_dashboard/features/production_output/widgets/production_dialogs.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/work_order.model.dart';

// flutter test test/features/production_output/widgets/record_output_dialog_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// The reason dialog overflowed small windows, recorded the output even when
// cancelled, and dropped the notes.

void main() {
  Map<String, dynamic>? result;
  late bool closed;

  Future<void> openAt(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    double keyboard = 0,
    Locale locale = const Locale('en'),
  }) async {
    result = null;
    closed = false;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<Map<String, dynamic>>(
                context: context,
                builder: (_) => RecordOutputDialog(
                  workOrder: WorkOrder(
                    branchId: 'b1',
                    businessId: 'biz1',
                    variantId: 'bread',
                    variantName: 'Bread',
                    plannedQuantity: 10,
                    targetDate: DateTime(2026, 12, 25),
                  ),
                ),
              );
              closed = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> record(WidgetTester tester, String quantity) async {
    await tester.enterText(find.byType(TextFormField), quantity);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  final material = find.byKey(const ValueKey('variance-reason-material'));
  final confirm = find.widgetWithText(ElevatedButton, 'Confirm');

  testWidgets('on plan records without asking why', (tester) async {
    await openAt(tester);
    await record(tester, '9,5');
    expect(result, {'quantity': 9.5, 'varianceReason': null, 'notes': null});
  });

  testWidgets('off plan asks why and keeps the notes', (tester) async {
    await openAt(tester);
    await record(tester, '6');
    expect(tester.widget<ElevatedButton>(confirm).onPressed, isNull);

    await tester.tap(material);
    await tester.enterText(
      find.byKey(const ValueKey('variance-notes')),
      ' Flour ran out ',
    );
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(result, {
      'quantity': 6.0,
      'varianceReason': 'material',
      'notes': 'Flour ran out',
    });
  });

  testWidgets('Cancel goes back to the quantity and records nothing', (
    tester,
  ) async {
    await openAt(tester);
    await record(tester, '6');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
    await tester.pumpAndSettle();
    expect(closed, isFalse);
    expect(material, findsNothing);
    expect(find.text('6'), findsOneWidget);

    // The corrected quantity can still be recorded.
    await record(tester, '10');
    expect(result?['quantity'], 10.0);
  });

  testWidgets('a quantity that is not one is refused', (tester) async {
    await openAt(tester);
    await record(tester, '0');
    expect(find.text('Invalid quantity'), findsOneWidget);
    expect(closed, isFalse);
  });

  for (final (size, keyboard) in [
    (const Size(360, 640), 300.0),
    (const Size(1280, 600), 280.0),
    (const Size(1280, 800), 0.0),
  ]) {
    for (final language in ['en', 'fr', 'rw', 'sw']) {
      testWidgets('fits ${size.width}x${size.height} in $language', (
        tester,
      ) async {
        await openAt(
          tester,
          size: size,
          keyboard: keyboard,
          locale: Locale(language),
        );
        await record(tester, '6');
        expect(tester.takeException(), isNull);

        // Everything can be reached, and the buttons are on screen throughout.
        final notes = find.byKey(const ValueKey('variance-notes'));
        await tester.ensureVisible(notes);
        await tester.pumpAndSettle();
        final confirmBox = tester.getRect(find.byType(ElevatedButton).last);
        expect(confirmBox.bottom, lessThanOrEqualTo(size.height - keyboard));
        expect(confirmBox.top, greaterThan(tester.getRect(notes).center.dy));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('two columns when wide, one on a phone', (tester) async {
    final machine = find.byKey(const ValueKey('variance-reason-machine'));
    await openAt(tester);
    await record(tester, '6');
    expect(tester.getTopLeft(machine).dy, tester.getTopLeft(material).dy);

    await tester.pumpWidget(const SizedBox());
    await openAt(tester, size: const Size(360, 640));
    await record(tester, '6');
    expect(
      tester.getTopLeft(material).dy,
      greaterThan(tester.getTopLeft(machine).dy),
    );
  });
}
