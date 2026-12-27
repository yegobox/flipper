import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_sidebar.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_topbar.dart';
import 'package:flipper_web/modules/accounting/shell/mobile/accounting_mobile_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';

void main() {
  for (final fails in [false, true]) {
    testWidgets('sidebar refresh ${fails ? 'fails' : 'succeeds'}', (
      tester,
    ) async {
      final container = await pumpBooks(
        tester,
        const SizedBox(width: 260, child: AccountingAccountFooter()),
        overrides: [
          accountingPostSyncBootstrapProvider.overrideWith((ref) async {
            if (fails) throw StateError('no cloud');
          }),
        ],
      );
      // As in the app, where the Books shell listens to it: without a
      // listener Riverpod never runs the retries.
      container.listen(accountingPostSyncBootstrapProvider, (_, _) {});
      await tapAndSettle(tester, find.byType(AccountingAccountFooter));
      await tester.tap(find.text(booksEn.booksRefreshFromCloud));
      await pumpUntilRefreshGivesUp(tester);
      if (fails) {
        expect(find.textContaining('no cloud'), findsOneWidget);
        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      } else {
        expectMessage(tester, booksEn.booksDataRefreshed);
      }
    });
  }

  testWidgets('top bar: marking all read, then another month', (tester) async {
    await pumpBooks(
      tester,
      const AccountingTopbar(),
      overrides: [
        pendingCountProvider.overrideWithValue(0),
        accountingDateRangeProvider.overrideWith(
          (ref) => (DateTime(2026, 10), DateTime(2026, 10, 31)),
        ),
      ],
    );
    await tapAndSettle(
      tester,
      find.byTooltip(booksEn.booksNotifications).first,
    );
    await tapAndSettle(tester, find.text(booksEn.booksMarkAllRead));
    expectMessage(
      tester,
      booksEn.booksAllCaughtUp,
      detail: booksEn.booksNotificationsMarkedRead,
    );

    await tapAndSettle(tester, find.byTooltip(booksEn.booksFiscalPeriod).first);
    await tapAndSettle(tester, find.byType(PopupMenuItem<DateTime>).at(1));
    expectMessage(tester, booksEn.booksPeriodChanged, detail: 'Jan 2026');
  });

  test('the month menu reaches back into last year, not further', () {
    List<String> listed(DateTime shown, DateTime now) => [
      for (final (year, months) in periodMenuMonths(shown, now))
        '$year: ${months.first.month}-${months.last.month}',
    ];
    final january = DateTime(2027, 1, 5);
    expect(listed(january, january), ['2027: 1-12', '2026: 2-12']);
    expect(listed(DateTime(2026, 12, 31), january), [
      '2026: 1-12',
      '2027: 1-12',
    ]);
    final december = DateTime(2026, 12, 28);
    expect(listed(december, december), ['2026: 1-12']);
  });

  testWidgets('top bar: back from last year to this one', (tester) async {
    final year = DateTime.now().year;
    await pumpBooks(
      tester,
      const AccountingTopbar(),
      overrides: [
        pendingCountProvider.overrideWithValue(0),
        accountingDateRangeProvider.overrideWith(
          (ref) => (DateTime(year - 1, 12), DateTime(year - 1, 12, 31)),
        ),
      ],
    );
    await tapAndSettle(tester, find.byTooltip(booksEn.booksFiscalPeriod).first);
    final item = find.widgetWithText(PopupMenuItem<DateTime>, 'Jan $year');
    await tester.ensureVisible(item);
    await tapAndSettle(tester, item);
    expectMessage(tester, booksEn.booksPeriodChanged, detail: 'Jan $year');
  });

  testWidgets('phone header: the bell with nothing pending', (tester) async {
    await pumpBooks(
      tester,
      const AccountingMobileHeader(),
      size: const Size(400, 800),
      overrides: [
        pendingCountProvider.overrideWithValue(0),
        accountingFiscalYearLabelProvider.overrideWithValue('FY 2026'),
      ],
    );
    await tapAndSettle(tester, find.byIcon(Icons.notifications_outlined));
    expectMessage(
      tester,
      booksEn.booksAllCaughtUp,
      tone: FlipperMessageTone.success,
    );
  });
}
