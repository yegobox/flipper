import 'package:flipper_ai_feature/src/widgets/flo/flo_composer.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_header.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_home_view.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget body, {Locale? locale}) => MaterialApp(
      locale: locale,
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      home: Scaffold(body: body),
    );

void _phoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('with actions in the app bar, the mode switch spans the row', (
    tester,
  ) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(FloHeader(
      mode: FloPanelMode.askFlo,
      onModeChanged: (_) {},
      isMobile: true,
      actionsInAppBar: true,
    )));

    final l10n = tester.element(find.byType(FloHeader)).flipperL10n;
    InkWell tabOf(String label) => tester.widget<InkWell>(find.ancestor(
          of: find.text(label),
          matching: find.byType(InkWell),
        ));
    final widths = [l10n.floAskFlo, l10n.floTeamTab, l10n.floMessages]
        .map((label) => tester.getSize(find.byWidget(tabOf(label))).width)
        .toList();

    expect(tester.takeException(), isNull);
    expect(widths.toSet(), hasLength(1));
    // The tabs together fill the row bar its padding and the pill's inset.
    expect(widths.reduce((a, b) => a + b), greaterThan(390 - 40));
  });

  testWidgets('phone suggestions stack at natural height, not a fixed grid', (
    tester,
  ) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(SingleChildScrollView(
      child: FloHomeView(
        shopName: 'Shop',
        isMobile: true,
        onSuggestionTap: (_) {},
      ),
    )));

    expect(find.byType(GridView), findsNothing);
  });

  testWidgets('desktop suggestions keep two columns, rows as tall as needed',
      (tester) async {
    tester.view.physicalSize = const Size(860, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(
      SingleChildScrollView(
        child: FloHomeView(shopName: 'Shop', onSuggestionTap: (_) {}),
      ),
      locale: const Locale('fr'),
    ));
    await tester.pumpAndSettle();

    // French descriptions wrap further and must never be cut off.
    expect(tester.takeException(), isNull);
    final rows = find.byType(IntrinsicHeight);
    expect(rows, findsNWidgets(2));
    final cards =
        find.descendant(of: rows.first, matching: find.byType(InkWell));
    expect(cards, findsNWidgets(2));
    expect(
        tester.getSize(cards.first).height, tester.getSize(cards.last).height);
    expect(tester.getTopLeft(cards.first).dy, tester.getTopLeft(cards.last).dy);
  });

  test('greeting switches at noon and 5 pm', () {
    final l10n = lookupFlipperAppLocalizations(const Locale('en'));
    expect(FloHomeView.greetingFor(l10n, 0), l10n.floGoodMorning);
    expect(FloHomeView.greetingFor(l10n, 11), l10n.floGoodMorning);
    expect(FloHomeView.greetingFor(l10n, 12), l10n.floGoodAfternoon);
    expect(FloHomeView.greetingFor(l10n, 16), l10n.floGoodAfternoon);
    expect(FloHomeView.greetingFor(l10n, 17), l10n.floGoodEvening);
    expect(FloHomeView.greetingFor(l10n, 23), l10n.floGoodEvening);
  });

  testWidgets('Flo names no data source: there is only one', (tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(_app(Column(
      children: [
        FloHeader(
          mode: FloPanelMode.askFlo,
          onModeChanged: (_) {},
          isMobile: false,
          whatsAppConnected: true,
        ),
        Expanded(
          child: SingleChildScrollView(
            child: FloHomeView(shopName: 'Shop', onSuggestionTap: (_) {}),
          ),
        ),
        FloComposer(controller: controller, onSend: () {}),
      ],
    )));

    expect(find.textContaining('MiniData'), findsNothing);
    expect(find.text('WhatsApp'), findsWidgets);
  });

  testWidgets('a quick prompt asks who the business owes', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var sent = 0;
    await tester.pumpWidget(_app(FloComposer(
      controller: controller,
      onSend: () => sent++,
      showQuickPrompts: true,
    )));

    final l10n = tester.element(find.byType(FloComposer)).flipperL10n;
    await tester.tap(find.text(l10n.floQuickWhoWeOwe));
    await tester.pump();

    expect(sent, 1);
    expect(controller.text, l10n.floSuggestOweQuestion);
  });

  testWidgets('a connected WhatsApp says so and offers Manage', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var opened = 0;
    await tester.pumpWidget(_app(SingleChildScrollView(
      child: FloHomeView(
        shopName: 'Shop',
        onSuggestionTap: (_) {},
        whatsAppConnected: true,
        onConnectWhatsApp: () => opened++,
      ),
    )));

    final l10n = tester.element(find.byType(FloHomeView)).flipperL10n;
    expect(find.text(l10n.floWhatsAppConnectedDesc), findsOneWidget);
    expect(find.text(l10n.floWhatsAppSetupDesc), findsNothing);
    await tester.tap(find.text(l10n.floManage));
    expect(opened, 1);
  });
}
