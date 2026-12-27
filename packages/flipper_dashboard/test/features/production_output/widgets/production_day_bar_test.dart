import 'package:flipper_dashboard/features/production_output/providers/production_output_derived_providers.dart';
import 'package:flipper_dashboard/features/production_output/widgets/production_day_bar.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/features/production_output/widgets/production_day_bar_test.dart --dart-define=FLUTTER_TEST_ENV=true

void main() {
  final today = localDay(DateTime.now());

  Future<ProviderContainer> pumpBar(
    WidgetTester tester, {
    DateTime? day,
    Map<DateTime, int> counts = const {},
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        if (day != null) productionDayProvider.overrideWith((ref) => day),
        productionDayCountsProvider.overrideWithValue(counts),
      ],
    );
    addTearDown(container.dispose);
    // Keeps the autoDispose day alive between taps; dispose() closes it.
    container.listen(productionDayProvider, (_, _) {});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: const Scaffold(body: ProductionDayBar()),
        ),
      ),
    );
    return container;
  }

  IconButton arrow(WidgetTester tester, String tooltip) => tester.widget(
    find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    ),
  );

  testWidgets('the arrows step one week, Today goes back', (tester) async {
    final container = await pumpBar(tester);

    await tester.tap(find.byTooltip('Previous week'));
    await tester.pump();
    await tester.tap(find.byTooltip('Previous week'));
    await tester.pump();
    expect(container.read(productionDayProvider), shiftDay(today, -14));

    await tester.tap(find.byTooltip('Next week'));
    await tester.pump();
    expect(container.read(productionDayProvider), shiftDay(today, -7));

    await tester.tap(find.widgetWithText(TextButton, 'Today'));
    await tester.pump();
    expect(container.read(productionDayProvider), today);
  });

  testWidgets('the arrows stop where the date picker does', (tester) async {
    await pumpBar(tester, day: ProductionDayBar.firstDay);
    expect(arrow(tester, 'Previous week').onPressed, isNull);
    expect(arrow(tester, 'Next week').onPressed, isNotNull);

    await pumpBar(tester, day: ProductionDayBar.lastDay(today));
    expect(arrow(tester, 'Next week').onPressed, isNull);
    expect(arrow(tester, 'Previous week').onPressed, isNotNull);
  });

  testWidgets('a step near the end of the range lands on its last day', (
    tester,
  ) async {
    final last = ProductionDayBar.lastDay(today);
    final late = await pumpBar(tester, day: shiftDay(last, -3));
    await tester.tap(find.byTooltip('Next week'));
    await tester.pump();
    expect(late.read(productionDayProvider), last);

    final first = ProductionDayBar.firstDay;
    final early = await pumpBar(tester, day: shiftDay(first, 3));
    await tester.tap(find.byTooltip('Previous week'));
    await tester.pump();
    expect(early.read(productionDayProvider), first);
  });

  testWidgets('a step crosses the new year on the same weekday', (
    tester,
  ) async {
    final container = await pumpBar(tester, day: DateTime(2026, 12, 27));
    await tester.tap(find.byTooltip('Next week'));
    await tester.pump();
    expect(container.read(productionDayProvider), DateTime(2027, 1, 3));
  });

  testWidgets('the date is centred in a week without orders', (tester) async {
    final day = DateTime(2026, 3, 11);
    await pumpBar(tester, day: day);
    final cell = tester.getRect(
      find.byKey(const ValueKey('production-day-2026-3-11')),
    );
    final top = tester.getRect(find.text('Wed')).top - cell.top;
    final bottom = cell.bottom - tester.getRect(find.text('11')).bottom;
    expect((top - bottom).abs(), lessThanOrEqualTo(1));
  });

  testWidgets('the picker opens on the shown day and sets the pick', (
    tester,
  ) async {
    final container = await pumpBar(tester, day: DateTime(2026, 3, 10));

    await tester.tap(find.byIcon(Icons.calendar_today));
    await tester.pumpAndSettle();
    // One tap picks; there is no OK step.
    await tester.tap(
      find.byKey(const ValueKey('flipper-date-picker-day-2026-3-12')),
    );
    await tester.pumpAndSettle();

    expect(container.read(productionDayProvider), DateTime(2026, 3, 12));
  });

  test('shiftDay lands on local midnight across month and year ends', () {
    expect(shiftDay(DateTime(2026, 3, 1), -1), DateTime(2026, 2, 28));
    expect(shiftDay(DateTime(2026, 12, 31), 1), DateTime(2027, 1, 1));
    expect(shiftDay(DateTime(2026, 11, 23), 0), DateTime(2026, 11, 23));
  });

  Key dayKey(DateTime d) =>
      ValueKey('production-day-${d.year}-${d.month}-${d.day}');

  testWidgets('shows the week around the day with each day\'s count', (
    tester,
  ) async {
    // Wednesday 11 March 2026; en weeks start on Sunday.
    final wednesday = DateTime(2026, 3, 11);
    await pumpBar(
      tester,
      day: wednesday,
      counts: {DateTime(2026, 3, 9): 3, wednesday: 1},
    );
    for (var d = 8; d <= 14; d++) {
      expect(find.byKey(dayKey(DateTime(2026, 3, d))), findsOneWidget);
    }
    expect(find.byKey(dayKey(DateTime(2026, 3, 7))), findsNothing);
    expect(find.byKey(dayKey(DateTime(2026, 3, 15))), findsNothing);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('tapping a day of the week shows it', (tester) async {
    final container = await pumpBar(tester, day: DateTime(2026, 3, 11));
    await tester.tap(find.byKey(dayKey(DateTime(2026, 3, 13))));
    await tester.pump();
    expect(container.read(productionDayProvider), DateTime(2026, 3, 13));
  });

  testWidgets('phones stack the controls over the seven days', (tester) async {
    final container = await pumpBar(
      tester,
      day: DateTime(2026, 3, 11),
      size: const Size(390, 844),
    );
    expect(tester.takeException(), isNull);
    final first = tester.getTopLeft(find.byKey(dayKey(DateTime(2026, 3, 8))));
    final calendar = tester.getTopLeft(
      find.byKey(const ValueKey('production-day-calendar')),
    );
    expect(first.dy, greaterThan(calendar.dy));
    await tester.tap(find.byKey(dayKey(DateTime(2026, 3, 14))));
    await tester.pump();
    expect(container.read(productionDayProvider), DateTime(2026, 3, 14));
  });

  test('weekStart follows the locale week start', () {
    final wednesday = DateTime(2026, 3, 11);
    expect(ProductionDayBar.weekStart(wednesday, 0), DateTime(2026, 3, 8));
    expect(ProductionDayBar.weekStart(wednesday, 1), DateTime(2026, 3, 9));
    final sunday = DateTime(2026, 3, 15);
    expect(ProductionDayBar.weekStart(sunday, 1), DateTime(2026, 3, 9));
    expect(ProductionDayBar.weekStart(sunday, 0), sunday);
  });

  testWidgets('on desktop the calendar opens under its button', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpBar(tester, day: DateTime(2026, 3, 10));

    final button = tester.getRect(find.byIcon(Icons.calendar_today));
    await tester.tap(find.byIcon(Icons.calendar_today));
    await tester.pumpAndSettle();

    final panel = tester.getRect(
      find.byKey(const ValueKey('flipper-date-picker-panel')),
    );
    expect(panel.top, greaterThanOrEqualTo(button.bottom));
    expect(panel.top - button.bottom, lessThan(24));
  });
}
