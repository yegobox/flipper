import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import 'accounting_unit_test_overrides.dart';

/// English texts, so a test names the message by its key.
final booksEn = lookupFlipperAppLocalizations(const Locale('en'));

/// Pumps one Books screen for the shop `biz`, signed in as its owner.
Future<ProviderContainer> pumpBooks(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  Size size = const Size(1400, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...accountingUnitTestOverrides(),
        accountingBusinessIdProvider.overrideWithValue('biz'),
        accountingCurrencyProvider.overrideWithValue('RWF'),
        accountingUserNameProvider.overrideWithValue('Owner'),
        accountingUserRoleProvider.overrideWithValue('Admin'),
        accountingPeriodLabelProvider.overrideWithValue('Oct 2026'),
        accountingAccountsProvider.overrideWithValue(
          defaultChartOfAccountsSeed,
        ),
        ...overrides,
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
}

/// The one message on screen says [title] (and [detail]) with [icon], or with
/// the icon of [tone].
void expectMessage(
  WidgetTester tester,
  String title, {
  String? detail,
  FlipperMessageTone tone = FlipperMessageTone.success,
  IconData? icon,
}) {
  final message = find.byType(SnackBar);
  expect(message, findsOneWidget, reason: 'no message "$title"');
  Finder inside(Finder f) => find.descendant(of: message, matching: f);
  expect(inside(find.text(title)), findsOneWidget);
  if (detail != null) {
    expect(inside(find.textContaining(detail)), findsOneWidget);
  }
  final expected =
      icon ??
      switch (tone) {
        FlipperMessageTone.success => Icons.check_circle_rounded,
        FlipperMessageTone.error => Icons.error_outline_rounded,
        FlipperMessageTone.warning => Icons.warning_amber_rounded,
        FlipperMessageTone.info => Icons.info_outline_rounded,
      };
  expect(inside(find.byIcon(expected)), findsOneWidget);
}

/// The text of every button on screen, in order, whatever kind of button it is.
/// Icon buttons have no text, so they are not in the list.
List<String?> buttonLabels(WidgetTester tester) =>
    _textsIn(tester, find.bySubtype<ButtonStyleButton>());

/// What the open menu offers, in order.
List<String?> menuLabels(WidgetTester tester) =>
    _textsIn(tester, find.byType(PopupMenuItem<String>));

List<String?> _textsIn(WidgetTester tester, Finder parents) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(of: parents, matching: find.byType(Text)),
  ))
    text.data,
];

/// The page has no button, and nothing else on it reacts to a tap.
void expectReadOnly(WidgetTester tester) {
  expect(buttonLabels(tester), isEmpty);
  expect(find.semantics.byAction(SemanticsAction.tap), findsNothing);
}

/// Waits for the message of a failed cloud refresh, which Books first retries
/// for 14 seconds behind a spinner.
Future<void> pumpUntilRefreshGivesUp(WidgetTester tester) async {
  for (var i = 0; i < 20 && find.byType(SnackBar).evaluate().isEmpty; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await tester.pumpAndSettle();
}

/// Taps [target], waits for the page to settle and lets the message come in.
Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}
