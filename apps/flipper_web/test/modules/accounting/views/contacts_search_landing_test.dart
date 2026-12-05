import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/views/desktop/contacts_views.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_show_more.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

AccountingContact _person(int i, {String prefix = 'Customer'}) =>
    AccountingContact(
      id: 'P-$i',
      name: '$prefix $i',
      contact: '',
      phone: '',
      email: '',
      tin: '',
      since: '',
      terms: '',
      balance: 0,
      uuid: 'uuid-$i',
    );

/// More people than one page holds, so a late one is off the first page.
final _customers = [
  for (var i = 0; i < kAccountingTablePageSize + 20; i++) _person(i),
];
final _suppliers = [for (var i = 0; i < 3; i++) _person(i, prefix: 'Vendor')];

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  bool isCustomer = true,
  AccountingFocus? focus,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        // No branch: the one-time party backfill stays off.
        partyBranchIdProvider.overrideWithValue(''),
        accountingCustomersProvider.overrideWithValue(_customers),
        accountingSuppliersProvider.overrideWithValue(_suppliers),
        if (focus != null) accountingFocusProvider.overrideWith((ref) => focus),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: AccountingContactsView(isCustomer: isCustomer)),
      ),
    ),
  );
  await tester.pump();
  return ProviderScope.containerOf(
    tester.element(find.byType(AccountingContactsView)),
  );
}

/// Data rows of the contacts table that are tinted.
int _tintedRows(WidgetTester tester) => tester
    .widget<Table>(find.byType(Table))
    .children
    .where(
      (r) =>
          r.decoration is BoxDecoration &&
          (r.decoration! as BoxDecoration).color == AccountingTokens.accentTint,
    )
    .length;

/// The name in the one tinted data row.
String? _tintedName(WidgetTester tester) {
  final row = tester
      .widget<Table>(find.byType(Table))
      .children
      .singleWhere(
        (r) =>
            r.decoration is BoxDecoration &&
            (r.decoration! as BoxDecoration).color ==
                AccountingTokens.accentTint,
      );
  for (final cell in row.children) {
    final names = find
        .descendant(
          of: find.byWidget(cell),
          matching: find.textContaining(RegExp(r'^(Customer|Vendor) \d+$')),
        )
        .evaluate();
    if (names.isNotEmpty) return (names.first.widget as Text).data;
  }
  return null;
}

/// [row] lies inside the page's viewport, not merely built.
void _expectOnScreen(WidgetTester tester, Finder row) {
  final viewport = tester.getRect(find.byType(Scrollable).first);
  final rect = tester.getRect(row);
  expect(rect.top, greaterThanOrEqualTo(viewport.top));
  expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
}

void main() {
  testWidgets('a customer result clears the table search, widens the page, '
      'scrolls to and tints the row, and opens it', (tester) async {
    final container = await _pump(tester);
    await tester.enterText(find.byType(TextField), 'Customer 5');
    await tester.pump();
    final last = _customers.last;
    expect(find.text(last.name), findsNothing);

    container.read(accountingFocusProvider.notifier).state = AccountingFocus(
      kind: AccountingSearchKind.customer,
      key: last.uuid!,
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(container.read(accountingFocusProvider), isNull);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    expect(container.read(contactsUiProvider)?.detailContact?.uuid, last.uuid);
    expect(container.read(contactsUiProvider)?.isCustomer, isTrue);
    _expectOnScreen(tester, find.text(last.name));
    expect(_tintedRows(tester), 1);
    expect(_tintedName(tester), last.name);

    await tester.pump(const Duration(seconds: 4));
    expect(_tintedRows(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a supplier result waiting when Suppliers opens is taken', (
    tester,
  ) async {
    final container = await _pump(
      tester,
      isCustomer: false,
      focus: const AccountingFocus(
        kind: AccountingSearchKind.supplier,
        key: 'uuid-1',
      ),
    );
    await tester.pump();

    expect(container.read(accountingFocusProvider), isNull);
    expect(container.read(contactsUiProvider)?.detailContact?.name, 'Vendor 1');
    expect(container.read(contactsUiProvider)?.isCustomer, isFalse);
    _expectOnScreen(tester, find.text('Vendor 1'));
    expect(_tintedRows(tester), 1);
    expect(_tintedName(tester), 'Vendor 1');
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a contact that is gone is dropped and nothing opens', (
    tester,
  ) async {
    final container = await _pump(tester);
    container
        .read(accountingFocusProvider.notifier)
        .state = const AccountingFocus(
      kind: AccountingSearchKind.customer,
      key: 'uuid-missing',
    );
    await tester.pump();
    await tester.pump();

    expect(container.read(accountingFocusProvider), isNull);
    expect(container.read(contactsUiProvider), isNull);
    expect(_tintedRows(tester), 0);
  });

  testWidgets('a result for the other kind is left alone', (tester) async {
    final container = await _pump(tester);
    const toSupplier = AccountingFocus(
      kind: AccountingSearchKind.supplier,
      key: 'uuid-1',
    );
    container.read(accountingFocusProvider.notifier).state = toSupplier;
    await tester.pump();

    expect(container.read(accountingFocusProvider), toSupplier);
    expect(container.read(contactsUiProvider), isNull);
  });

  testWidgets('leaving while the tint is showing cancels its timer', (
    tester,
  ) async {
    final container = await _pump(tester);
    container
        .read(accountingFocusProvider.notifier)
        .state = const AccountingFocus(
      kind: AccountingSearchKind.customer,
      key: 'uuid-0',
    );
    await tester.pump();
    expect(_tintedRows(tester), 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
  });
}
