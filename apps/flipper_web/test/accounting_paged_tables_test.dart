import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_data_table.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_icon.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_show_more.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  List overrides = const [],
}) async {
  tester.view.physicalSize = const Size(1400, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [...overrides],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pump();
}

Finder _showMore() => find.byKey(const Key('accountingShowMore'));

String _showMoreLabel(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: _showMore(), matching: find.byType(Text)))
    .data!;

void main() {
  group('AccountingDataTable', () {
    Widget table(int count, {void Function(int)? onTap, int pageSize = 100}) =>
        AccountingDataTable(
          columns: const [AccountingTableColumn(label: 'Name')],
          rows: [
            for (var i = 0; i < count; i++) [Text('row $i')],
          ],
          onRowTap: onTap,
          pageSize: pageSize,
        );

    testWidgets('a long table shows one page, then more on each tap', (
      tester,
    ) async {
      await _pump(tester, table(250));

      expect(find.text('row 99'), findsOneWidget);
      expect(find.text('row 100'), findsNothing);
      expect(_showMoreLabel(tester), 'Show 100 more');

      await tester.ensureVisible(_showMore());
      await tester.tap(_showMore());
      await tester.pump();
      expect(find.text('row 199'), findsOneWidget);
      expect(_showMoreLabel(tester), 'Show 50 more');

      await tester.ensureVisible(_showMore());
      await tester.tap(_showMore());
      await tester.pump();
      expect(find.text('row 249'), findsOneWidget);
      expect(_showMore(), findsNothing);
    });

    testWidgets('a custom page size labels and reveals that many rows', (
      tester,
    ) async {
      await _pump(tester, table(50, pageSize: 20));

      expect(find.text('row 19'), findsOneWidget);
      expect(find.text('row 20'), findsNothing);
      expect(_showMoreLabel(tester), 'Show 20 more');

      await tester.ensureVisible(_showMore());
      await tester.tap(_showMore());
      await tester.pump();
      expect(find.text('row 39'), findsOneWidget);
      expect(find.text('row 40'), findsNothing);
      expect(_showMoreLabel(tester), 'Show 10 more');
    });

    testWidgets('a highlighted row past the page widens it, tinted and keyed', (
      tester,
    ) async {
      final key = GlobalKey();
      await _pump(
        tester,
        AccountingDataTable(
          columns: const [AccountingTableColumn(label: 'Name')],
          rows: [
            for (var i = 0; i < 250; i++) [Text('row $i')],
          ],
          pageSize: 100,
          highlightIndex: 120,
          highlightKey: key,
        ),
      );

      // The page holding row 120 is shown, and no more.
      expect(find.text('row 199'), findsOneWidget);
      expect(find.text('row 200'), findsNothing);
      expect(
        find.descendant(of: find.byKey(key), matching: find.text('row 120')),
        findsOneWidget,
      );
      final tinted = tester
          .widget<Table>(find.byType(Table))
          .children
          .where(
            (r) =>
                r.decoration is BoxDecoration &&
                (r.decoration! as BoxDecoration).color ==
                    AccountingTokens.accentTint,
          );
      expect(tinted, hasLength(1));
    });

    testWidgets('a short table has no button; row taps keep their index', (
      tester,
    ) async {
      int? tapped;
      await _pump(tester, table(3, onTap: (i) => tapped = i));

      expect(_showMore(), findsNothing);
      await tester.tap(find.text('row 2'));
      expect(tapped, 2);
    });
  });

  group('AccountingDocListView', () {
    AccountingDocument doc(int i) => AccountingDocument(
      id: 'INV-${i.toString().padLeft(4, '0')}',
      who: 'Customer $i',
      date: '2026-11-01',
      due: '2026-11-30',
      status: DocStatus.sent,
      lines: const [],
    );

    testWidgets('invoices show one page and a button for the rest', (
      tester,
    ) async {
      await _pump(
        tester,
        const AccountingDocListView(kind: DocKind.invoice),
        overrides: [
          accountingInvoicesProvider.overrideWithValue([
            for (var i = 0; i < kAccountingTablePageSize + 30; i++) doc(i),
          ]),
          accountingCurrencyProvider.overrideWithValue('RWF'),
        ],
      );

      expect(find.text('INV-0099'), findsOneWidget);
      expect(find.text('INV-0100'), findsNothing);
      expect(_showMoreLabel(tester), 'Show 30 more');

      await tester.ensureVisible(_showMore());
      await tester.tap(_showMore());
      await tester.pump();
      expect(find.text('INV-0129'), findsOneWidget);
      expect(_showMore(), findsNothing);
    });

    AccountingDocument uniqueDoc(
      int i, {
      String? id,
      String who = 'Customer',
      int total = 100,
      DocStatus status = DocStatus.sent,
    }) => AccountingDocument(
      id: id ?? 'INV-${i.toString().padLeft(4, '0')}',
      who: '$who $i',
      date: '2026-11-01',
      due: '2026-11-30',
      status: status,
      lines: const [],
      uuid: 'uuid-$i',
      total: total,
    );

    Future<ProviderContainer> pumpList(
      WidgetTester tester,
      List<AccountingDocument> docs,
    ) async {
      await _pump(
        tester,
        const AccountingDocListView(kind: DocKind.invoice),
        overrides: [
          accountingInvoicesProvider.overrideWithValue(docs),
          accountingCurrencyProvider.overrideWithValue('RWF'),
        ],
      );
      return ProviderScope.containerOf(
        tester.element(find.byType(AccountingDocListView)),
      );
    }

    List<DataRow> tableRows(WidgetTester tester) =>
        tester.widget<DataTable>(find.byType(DataTable)).rows;

    testWidgets(
      'a search result clears the tab, widens the page and opens it',
      (tester) async {
        final docs = [for (var i = 0; i < 160; i++) uniqueDoc(i)];
        final container = await pumpList(tester, docs);
        container.read(docTabFilterProvider.notifier).state =
            DocTabFilter.draft;
        await tester.pump();
        expect(find.byType(DataTable), findsNothing);

        container
            .read(accountingFocusProvider.notifier)
            .state = AccountingFocus(
          kind: AccountingSearchKind.invoice,
          key: 'uuid-150',
        );
        await tester.pump();
        await tester.pump();

        expect(container.read(docTabFilterProvider), DocTabFilter.all);
        expect(container.read(accountingFocusProvider), isNull);
        expect(find.text('INV-0150'), findsOneWidget);
        expect(container.read(billingUiProvider)?.preview?.uuid, 'uuid-150');
        expect(tableRows(tester).where((r) => r.color != null), hasLength(1));

        await tester.pump(const Duration(seconds: 4));
        expect(tableRows(tester).where((r) => r.color != null), isEmpty);
      },
    );

    testWidgets(
      'a far result filters the table to its number instead of building every '
      'row up to it',
      (tester) async {
        final docs = [for (var i = 0; i < 1200; i++) uniqueDoc(i)];
        final container = await pumpList(tester, docs);

        container
            .read(accountingFocusProvider.notifier)
            .state = AccountingFocus(
          kind: AccountingSearchKind.invoice,
          key: 'uuid-1100',
        );
        await tester.pump();
        await tester.pump();

        // Only the match's number, never the 1,101 rows above it.
        final rows = tableRows(tester);
        expect(rows.length, lessThanOrEqualTo(kAccountingTablePageSize));
        expect(rows, hasLength(1));
        expect(
          find.descendant(
            of: find.byType(DataTable),
            matching: find.text('INV-1100'),
          ),
          findsOneWidget,
        );
        expect(rows.single.color, isNotNull);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          'INV-1100',
        );
        expect(container.read(billingUiProvider)?.preview?.uuid, 'uuid-1100');
        await tester.pump(const Duration(seconds: 4));

        // Typing over it searches as usual; clearing it brings the page back.
        await tester.enterText(find.byType(TextField), 'INV-110');
        await tester.pump(const Duration(milliseconds: 300));
        expect(tableRows(tester), hasLength(10));
        await tester.enterText(find.byType(TextField), '');
        await tester.pump(const Duration(milliseconds: 300));
        expect(tableRows(tester), hasLength(kAccountingTablePageSize));
      },
    );

    testWidgets('a result in a sorted table is found in the sorted order', (
      tester,
    ) async {
      final container = await pumpList(tester, [
        uniqueDoc(1, total: 300),
        uniqueDoc(2, total: 100),
      ]);
      await tester.tap(find.text('Amount'));
      await tester.pump();

      container.read(accountingFocusProvider.notifier).state = AccountingFocus(
        kind: AccountingSearchKind.invoice,
        key: 'uuid-1',
      );
      await tester.pump();
      await tester.pump();

      final rows = tableRows(tester);
      expect(rows[0].color, isNull);
      expect(rows[1].color, isNotNull);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('two documents with the same number: the right one is marked', (
      tester,
    ) async {
      final docs = [
        uniqueDoc(1, id: 'INV-2', who: 'Alpha'),
        uniqueDoc(2, id: 'INV-2', who: 'Beta'),
      ];
      final container = await pumpList(tester, docs);
      container.read(accountingFocusProvider.notifier).state = AccountingFocus(
        kind: AccountingSearchKind.invoice,
        key: 'uuid-2',
      );
      await tester.pump();
      await tester.pump();

      final rows = tableRows(tester);
      expect(rows[0].color, isNull);
      expect(rows[1].color, isNotNull);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a result for the other kind is left alone', (tester) async {
      final container = await pumpList(tester, [uniqueDoc(1)]);
      container.read(accountingFocusProvider.notifier).state = AccountingFocus(
        kind: AccountingSearchKind.bill,
        key: 'uuid-1',
      );
      await tester.pump();

      expect(container.read(accountingFocusProvider), isNotNull);
      expect(tableRows(tester).where((r) => r.color != null), isEmpty);
    });

    testWidgets('a tab chip filters the list', (tester) async {
      final container = await pumpList(tester, [
        uniqueDoc(1),
        uniqueDoc(2, status: DocStatus.draft),
      ]);

      await tester.tap(find.text('Draft (1)'));
      await tester.pump();

      expect(container.read(docTabFilterProvider), DocTabFilter.draft);
      expect(tableRows(tester), hasLength(1));
    });

    testWidgets('a bill result lands on the bill in Bills', (tester) async {
      final bills = [
        uniqueDoc(1, id: 'BILL-1', who: 'Supplier'),
        uniqueDoc(2, id: 'BILL-2', who: 'Supplier'),
      ];
      await _pump(
        tester,
        const AccountingDocListView(kind: DocKind.bill),
        overrides: [
          accountingBillsProvider.overrideWithValue(bills),
          accountingCurrencyProvider.overrideWithValue('RWF'),
        ],
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AccountingDocListView)),
      );
      container.read(accountingFocusProvider.notifier).state =
          const AccountingFocus(kind: AccountingSearchKind.bill, key: 'uuid-2');
      await tester.pump();
      await tester.pump();

      expect(container.read(accountingFocusProvider), isNull);
      expect(container.read(billingUiProvider)?.preview?.uuid, 'uuid-2');
      final rows = tableRows(tester);
      expect(rows[0].color, isNull);
      expect(rows[1].color, isNotNull);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('sorting by amount, searching and chip counts', (tester) async {
      final docs = [
        uniqueDoc(1, who: 'Alpha', total: 300),
        uniqueDoc(2, who: 'Beta', total: 100, status: DocStatus.draft),
        uniqueDoc(3, who: 'Alpha', total: 200, status: DocStatus.paid),
      ];
      await pumpList(tester, docs);
      expect(find.text('All (3)'), findsOneWidget);
      expect(find.text('Draft (1)'), findsOneWidget);

      await tester.tap(find.text('Amount'));
      await tester.pump();
      var ids = [
        for (final r in tableRows(tester))
          ((r.cells.first.child as KeyedSubtree).child as Text).data,
      ];
      expect(ids, ['INV-0002', 'INV-0003', 'INV-0001']);

      await tester.tap(find.text('Amount'));
      await tester.pump();
      ids = [
        for (final r in tableRows(tester))
          ((r.cells.first.child as KeyedSubtree).child as Text).data,
      ];
      expect(ids, ['INV-0001', 'INV-0003', 'INV-0002']);

      await tester.enterText(find.byType(TextField), 'alpha');
      await tester.pump(const Duration(milliseconds: 300));
      expect(tableRows(tester), hasLength(2));
      expect(find.text('All (2)'), findsOneWidget);
      expect(find.text('Draft (0)'), findsOneWidget);
    });
  });

  testWidgets('RecurringIconBox draws its icon', (tester) async {
    await _pump(tester, const RecurringIconBox(icon: AccIcon.plus));
    expect(find.byType(AccountingIcon), findsOneWidget);
  });
}
