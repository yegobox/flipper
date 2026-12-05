import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/views/desktop/journal_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/accounting_unit_test_overrides.dart';

const _cash = Account(
  code: '1010',
  name: 'Cash on Hand',
  type: AccountType.asset,
  sub: 'Current assets',
  normal: AccountNormal.debit,
  bal: 0,
);
const _bank = Account(
  code: '1020',
  name: 'Bank',
  type: AccountType.asset,
  sub: 'Current assets',
  normal: AccountNormal.debit,
  bal: 0,
);
const _sales = Account(
  code: '4010',
  name: 'Sales Revenue',
  type: AccountType.income,
  sub: 'Revenue',
  normal: AccountNormal.credit,
  bal: 0,
);

/// [count] posted cash sales of 100 each, newest first as the journal
/// streams emit them; entry `i` is `Sale · i`, so `Sale · 0` is the oldest.
List<JournalEntry> _journal(int count) => [
  for (var i = count - 1; i >= 0; i--)
    JournalEntry(
      id: 'JE-$i',
      date: 'Nov 1',
      memo: 'Sale · $i',
      ref: 'R$i',
      status: JournalStatus.posted,
      src: 'POS',
      lines: const [
        JournalLine(ac: '1010', dr: 100),
        JournalLine(ac: '4010', cr: 100),
      ],
    ),
];

Future<void> _pump(
  WidgetTester tester,
  Widget view, {
  required List<JournalEntry> journal,
  String code = '1010',
  bool loading = false,
  AccountingFocus? focus,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final total = journal.length * 100;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...accountingUnitTestOverrides(),
        accountingJournalProvider.overrideWithValue(journal),
        accountingAccountsProvider.overrideWithValue([
          Account(
            code: _cash.code,
            name: _cash.name,
            type: _cash.type,
            sub: _cash.sub,
            normal: _cash.normal,
            bal: total,
          ),
          Account(
            code: _sales.code,
            name: _sales.name,
            type: _sales.type,
            sub: _sales.sub,
            normal: _sales.normal,
            bal: total,
          ),
          _bank,
        ]),
        accountingCurrencyProvider.overrideWithValue('RWF'),
        accountingLoadingProvider.overrideWithValue(loading),
        ledgerAccountCodeProvider.overrideWith((ref) => code),
        if (focus != null) accountingFocusProvider.overrideWith((ref) => focus),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: view),
      ),
    ),
  );
  await tester.pump();
}

int _rowsBuilt() => find.textContaining('Sale · ').evaluate().length;

ProviderContainer _container(WidgetTester tester, Type view) =>
    ProviderScope.containerOf(tester.element(find.byType(view)));

/// A posting or entry row tinted as a search result.
Finder _tinted(String memo) => find.ancestor(
  of: find.text(memo),
  matching: find.byWidgetPredicate(
    (w) => w is Container && w.color == AccountingTokens.accentTint,
  ),
);

/// [row] lies inside the list's viewport. A lazy list also builds rows in its
/// cache extent, off screen, so finding the widget alone proves nothing.
void _expectOnScreen(WidgetTester tester, Finder row) {
  final viewport = tester.getRect(find.byType(Scrollable).first);
  final rect = tester.getRect(row);
  expect(rect.top, greaterThanOrEqualTo(viewport.top));
  expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
}

void main() {
  group('General ledger', () {
    testWidgets('builds only the rows on screen', (tester) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: _journal(5000),
      );

      expect(_rowsBuilt(), inInclusiveRange(1, 100));
      // Oldest first, opening at zero.
      expect(find.text('Sale · 0'), findsOneWidget);
      expect(find.text(money(100)), findsWidgets);
      expect(find.textContaining(money(500000)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolls to the last posting, which lands on the closing '
        'balance', (tester) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: _journal(2000),
      );

      await tester.scrollUntilVisible(
        find.text('Sale · 1999'),
        3000,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 200,
      );

      expect(find.text('Sale · 1999'), findsOneWidget);
      expect(find.text(money(200000)), findsWidgets);
      expect(_rowsBuilt(), lessThan(100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('an account with no postings shows an empty card', (
      tester,
    ) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: _journal(10),
        code: '1020',
      );

      expect(_rowsBuilt(), 0);
      expect(find.text('Bank'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('picking another account shows its postings', (tester) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: _journal(3),
      );

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('4010 · Sales Revenue').last);
      await tester.pumpAndSettle();

      final container = _container(tester, AccountingGeneralLedgerView);
      expect(container.read(ledgerAccountCodeProvider), '4010');
      expect(_rowsBuilt(), 3);
      expect(tester.takeException(), isNull);
    });

    test('postings follow the selected account', () {
      final container = ProviderContainer(
        overrides: [
          accountingJournalProvider.overrideWithValue(_journal(3)),
          accountingAccountsProvider.overrideWithValue([_cash, _sales]),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(generalLedgerPostingsProvider), isEmpty);
      container.read(ledgerAccountCodeProvider.notifier).state = '4010';
      final postings = container.read(generalLedgerPostingsProvider);
      expect(postings.map((p) => p.memo), ['Sale · 0', 'Sale · 1', 'Sale · 2']);
      expect(postings.last.balance, _sales.bal);
    });
  });

  group('Journal', () {
    testWidgets('builds only the entries on screen', (tester) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: _journal(3000),
      );

      expect(_rowsBuilt(), inInclusiveRange(1, 100));
      // Newest first, as the stream emits.
      expect(find.text('Sale · 2999'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.text('Sale · 0'),
        3000,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 300,
      );
      expect(find.text('Sale · 0'), findsOneWidget);
    });

    testWidgets('the header filters by status and source', (tester) async {
      final journal = [
        ..._journal(3),
        const JournalEntry(
          id: 'JE-M',
          date: 'Nov 2',
          memo: 'Manual · rent',
          ref: 'M1',
          status: JournalStatus.pending,
          src: 'Manual',
          lines: [
            JournalLine(ac: '1010', cr: 50),
            JournalLine(ac: '4010', dr: 50),
          ],
        ),
      ];
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: journal,
        loading: true,
      );
      final l10n = tester
          .element(find.byType(AccountingJournalView))
          .flipperL10n;
      final container = _container(tester, AccountingJournalView);

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text(l10n.booksEntriesAwaitingApproval(1)), findsOneWidget);

      // Status chips.
      await tester.tap(find.text('${l10n.booksFilterPending} (1)'));
      await tester.pump();
      expect(container.read(journalFilterProvider), JournalFilter.pending);
      expect(_rowsBuilt(), 0);
      expect(find.text('Manual · rent'), findsOneWidget);

      // Source menu. The progress bar never settles, so pump a while.
      await tester.tap(find.text(l10n.booksFilter));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(l10n.booksAllSources), findsOneWidget);
      expect(find.byType(PopupMenuItem<String>), findsNWidgets(3));
      // All sources must carry a non-null value: PopupMenuButton treats a
      // null result as a dismissal and never calls onSelected.
      expect(
        tester
            .widgetList<PopupMenuItem<String>>(
              find.byType(PopupMenuItem<String>),
            )
            .first
            .value,
        '',
      );
      // A tap on the open menu's item misses its hit test here, so choose
      // through the button's own callback.
      final menu = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      menu.onSelected!('POS');
      await tester.pump();
      expect(container.read(journalSourceFilterProvider), 'POS');
      expect(find.text('Manual · rent'), findsNothing);

      // All sources clears the filter and the excluded entry returns.
      menu.onSelected!('');
      await tester.pump();
      expect(container.read(journalSourceFilterProvider), isNull);
      expect(find.text('Manual · rent'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    const manual = JournalEntry(
      id: 'JE-M',
      date: 'Nov 2',
      memo: 'Manual · rent',
      ref: 'M1',
      status: JournalStatus.posted,
      src: 'Manual',
      lines: [
        JournalLine(ac: '1010', cr: 50),
        JournalLine(ac: '4010', dr: 50),
      ],
      uuid: 'je-uuid-m',
    );
    const toManual = AccountingFocus(
      kind: AccountingSearchKind.journal,
      key: 'je-uuid-m',
    );
    Finder tinted(String memo) => find.ancestor(
      of: find.text(memo),
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.color == AccountingTokens.accentTint,
      ),
    );

    testWidgets(
      'a search result clears the filters hiding it, scrolls to it and tints it',
      (tester) async {
        // The match is the oldest of 3,000 rows: far below the first screen.
        await _pump(
          tester,
          AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
          journal: [..._journal(3000), manual],
        );
        final container = _container(tester, AccountingJournalView);
        container.read(journalSourceFilterProvider.notifier).state = 'POS';
        container.read(journalFilterProvider.notifier).state =
            JournalFilter.pending;
        await tester.pump();
        expect(find.text('Manual · rent'), findsNothing);

        container.read(accountingFocusProvider.notifier).state = toManual;
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(container.read(accountingFocusProvider), isNull);
        expect(container.read(journalSourceFilterProvider), isNull);
        expect(container.read(journalFilterProvider), JournalFilter.all);
        expect(find.text('Manual · rent'), findsOneWidget);
        expect(tinted('Manual · rent'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
        expect(tinted('Manual · rent'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a result in the middle of a long journal lands on it', (
      tester,
    ) async {
      // Real rows are shorter than any fixed guess: a jump by estimate alone
      // lands thousands of pixels away from an entry at index 1,500.
      final sales = _journal(3000);
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: [...sales.take(1500), manual, ...sales.skip(1500)],
      );
      final container = _container(tester, AccountingJournalView);

      container.read(accountingFocusProvider.notifier).state = toManual;
      for (var i = 0; i < 12; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Manual · rent'), findsOneWidget);
      expect(tinted('Manual · rent'), findsOneWidget);
      final rect = tester.getRect(find.text('Manual · rent'));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(900));
      // Its neighbours are on screen with it.
      expect(find.text('Sale · 1499'), findsOneWidget);
      expect(_rowsBuilt(), lessThan(100));
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a result above the rows on screen scrolls back up to it', (
      tester,
    ) async {
      final sales = _journal(3000);
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: [...sales.take(700), manual, ...sales.skip(700)],
      );
      final container = _container(tester, AccountingJournalView);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      expect(find.text('Sale · 0'), findsOneWidget);

      container.read(accountingFocusProvider.notifier).state = toManual;
      for (var i = 0; i < 12; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));

      expect(tinted('Manual · rent'), findsOneWidget);
      final rect = tester.getRect(find.text('Manual · rent'));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(900));
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a result waiting when the journal opens is taken', (
      tester,
    ) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: [..._journal(3), manual],
        focus: toManual,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final container = _container(tester, AccountingJournalView);
      expect(container.read(accountingFocusProvider), isNull);
      expect(tinted('Manual · rent'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('an entry that is gone is dropped; filters stay', (
      tester,
    ) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: _journal(3),
      );
      final container = _container(tester, AccountingJournalView);
      container.read(journalSourceFilterProvider.notifier).state = 'POS';
      container.read(accountingFocusProvider.notifier).state = toManual;
      await tester.pump();

      expect(container.read(accountingFocusProvider), isNull);
      expect(container.read(journalSourceFilterProvider), 'POS');
    });

    testWidgets('a result for another view is left alone', (tester) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: [..._journal(3), manual],
      );
      final container = _container(tester, AccountingJournalView);
      const toInvoice = AccountingFocus(
        kind: AccountingSearchKind.invoice,
        key: 'je-uuid-m',
      );
      container.read(accountingFocusProvider.notifier).state = toInvoice;
      await tester.pump();

      expect(container.read(accountingFocusProvider), toInvoice);
      expect(tinted('Manual · rent'), findsNothing);
    });

    testWidgets('an empty journal still says nothing matches', (tester) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: const [],
      );

      final l10n = tester
          .element(find.byType(AccountingJournalView))
          .flipperL10n;
      expect(find.text(l10n.booksNoEntriesMatchFilter), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Search landing', () {
    const other = JournalEntry(
      id: 'JE-BANK',
      date: 'Nov 3',
      memo: 'Bank fee',
      ref: 'B1',
      status: JournalStatus.posted,
      src: 'Manual',
      lines: [
        JournalLine(ac: '1020', cr: 10),
        JournalLine(ac: '4010', dr: 10),
      ],
    );

    testWidgets('the ledger scrolls to a posting on its account', (
      tester,
    ) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: _journal(2000),
      );
      final container = _container(tester, AccountingGeneralLedgerView);
      expect(find.text('Sale · 1500'), findsNothing);

      container
          .read(accountingFocusProvider.notifier)
          .state = const AccountingFocus(
        kind: AccountingSearchKind.journal,
        key: 'JE-1500',
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(container.read(accountingFocusProvider), isNull);
      expect(find.text('Sale · 1500'), findsOneWidget);
      _expectOnScreen(tester, find.text('Sale · 1500'));
      expect(_tinted('Sale · 1500'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
      expect(_tinted('Sale · 1500'), findsNothing);
    });

    testWidgets('the ledger leaves an entry for another account alone', (
      tester,
    ) async {
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: [other, ..._journal(3)],
      );
      final container = _container(tester, AccountingGeneralLedgerView);

      container
          .read(accountingFocusProvider.notifier)
          .state = const AccountingFocus(
        kind: AccountingSearchKind.journal,
        key: 'JE-BANK',
      );
      await tester.pump();

      expect(container.read(accountingFocusProvider), isNotNull);
    });

    testWidgets('the ledger tints only the entry the result names when two '
        'entries share a number', (tester) async {
      // Posted documents number entries by the clock, so two entries can
      // share `JE-7`; only their uuids tell them apart.
      JournalEntry posted(String memo, String uuid) => JournalEntry(
        id: 'JE-7',
        date: 'Nov 4',
        memo: memo,
        ref: memo,
        status: JournalStatus.posted,
        src: 'Bill',
        lines: const [
          JournalLine(ac: '1010', dr: 5),
          JournalLine(ac: '4010', cr: 5),
        ],
        uuid: uuid,
      );
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: [
          posted('Second · rent', 'je-uuid-b'),
          posted('First · rent', 'je-uuid-a'),
        ],
      );
      final container = _container(tester, AccountingGeneralLedgerView);

      container
          .read(accountingFocusProvider.notifier)
          .state = const AccountingFocus(
        kind: AccountingSearchKind.journal,
        key: 'je-uuid-b',
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(container.read(accountingFocusProvider), isNull);
      expect(_tinted('Second · rent'), findsOneWidget);
      _expectOnScreen(tester, find.text('Second · rent'));
      expect(_tinted('First · rent'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      expect(_tinted('Second · rent'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('switching account mid-scroll leaves the new ledger where it '
        'is', (tester) async {
      final bank = [
        for (var i = 0; i < 300; i++)
          JournalEntry(
            id: 'JE-B$i',
            date: 'Nov 5',
            memo: 'Bank · $i',
            ref: 'B$i',
            status: JournalStatus.posted,
            src: 'Manual',
            lines: const [
              JournalLine(ac: '1020', dr: 10),
              JournalLine(ac: '4010', cr: 10),
            ],
          ),
      ];
      await _pump(
        tester,
        const AccountingGeneralLedgerView(),
        journal: [...bank, ..._journal(2000)],
      );
      final container = _container(tester, AccountingGeneralLedgerView);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;

      container
          .read(accountingFocusProvider.notifier)
          .state = const AccountingFocus(
        kind: AccountingSearchKind.journal,
        key: 'JE-1500',
      );
      await tester.pump();
      // The first jump has gone out; the posting is not built yet.
      expect(position.pixels, greaterThan(0));
      expect(find.text('Sale · 1500'), findsNothing);

      container.read(ledgerAccountCodeProvider.notifier).state = '1020';
      position.jumpTo(0);
      for (var i = 0; i < 12; i++) {
        await tester.pump();
      }

      // Oldest first: the account opens on its first posting.
      expect(find.text('Bank · 299'), findsOneWidget);
      expect(position.pixels, 0);
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the journal clears its filters and scrolls to the entry', (
      tester,
    ) async {
      await _pump(
        tester,
        AccountingJournalView(onNewEntry: () {}, onRecordExpense: () {}),
        journal: _journal(2000),
      );
      final container = _container(tester, AccountingJournalView);
      container.read(journalFilterProvider.notifier).state =
          JournalFilter.pending;
      container.read(journalSourceFilterProvider.notifier).state = 'Manual';
      await tester.pump();
      expect(find.text('Sale · 500'), findsNothing);

      container
          .read(accountingFocusProvider.notifier)
          .state = const AccountingFocus(
        kind: AccountingSearchKind.journal,
        key: 'JE-500',
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(container.read(journalFilterProvider), JournalFilter.all);
      expect(container.read(journalSourceFilterProvider), isNull);
      expect(container.read(accountingFocusProvider), isNull);
      expect(find.text('Sale · 500'), findsOneWidget);
      _expectOnScreen(tester, find.text('Sale · 500'));
      expect(_tinted('Sale · 500'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  testWidgets('a loading button shows a spinner', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AccountingButton(label: 'Save', primary: true, isLoading: true),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Save'), findsNothing);
  });
}
