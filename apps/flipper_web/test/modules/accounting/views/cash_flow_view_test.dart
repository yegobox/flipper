import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Equipment paid from the bank.
const _journal = [
  JournalEntry(
    id: 'JE',
    date: '',
    memo: '',
    ref: '',
    status: JournalStatus.posted,
    src: 'Manual',
    lines: [
      JournalLine(ac: '1500', dr: 4000),
      JournalLine(ac: '1020', cr: 4000),
    ],
  ),
];

Future<void> _pump(WidgetTester tester, List<Account> chart) async {
  tester.view.physicalSize = const Size(1200, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        statementsTabProvider.overrideWith((ref) => StatementsTab.cashFlow),
        accountingLiquidBalancesProvider.overrideWithValue(const []),
        accountingAccountsProvider.overrideWithValue(chart),
        accountingJournalProvider.overrideWithValue(_journal),
        accountingPeriodLabelProvider.overrideWithValue('Oct 2026'),
      ],
      child: const MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: AccountingFinancialStatementsView()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the split waits for the chart of accounts', (tester) async {
    await _pump(tester, const []);
    expect(find.text('…'), findsNWidgets(3));
    expect(find.text('(4,000)'), findsOneWidget, reason: 'net change is known');

    await _pump(tester, defaultChartOfAccountsSeed);
    expect(find.text('…'), findsNothing);
    expect(find.text('(4,000)'), findsNWidgets(2), reason: 'investing and net');
    expect(find.text('0'), findsNWidgets(2));
  });
}
