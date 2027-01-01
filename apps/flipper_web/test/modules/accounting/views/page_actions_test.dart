import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/views/desktop/admin_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/aging_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/contacts_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';
import '../../../helpers/fake_party_repository.dart';

// Both documents and the balance are overdue: the moment to chase someone.
const _invoice = AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.overdue,
  lines: [DocLine(desc: 'Rice', qty: 1, price: 10000)],
  uuid: 'inv-uuid-7',
);

const _bill = AccountingDocument(
  id: 'BILL-4',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.overdue,
  lines: [DocLine(desc: 'Sugar', qty: 1, price: 5000)],
  uuid: 'bill-uuid-4',
);

const _owed = AgingRow(
  name: 'Globex',
  inv: 'INV-7',
  current: 0,
  d30: 10000,
  d60: 0,
  d90: 0,
);

const _globex = AccountingContact(
  id: 'C-1',
  name: 'Globex',
  contact: 'Ada',
  phone: '0780000000',
  email: 'ada@globex.test',
  tin: '',
  since: '',
  terms: '',
  balance: 0,
  uuid: 'uuid-1',
  partyId: 'party-1',
);

Future<ProviderContainer> _open(
  WidgetTester tester,
  Widget page, {
  BillingUiState? billing,
  ContactsUiState? contacts,
}) => pumpBooks(
  tester,
  page,
  overrides: [
    accountingInvoicesProvider.overrideWithValue(const [_invoice]),
    accountingBillsProvider.overrideWithValue(const [_bill]),
    accountingCustomersProvider.overrideWithValue(const [_globex]),
    accountingSuppliersProvider.overrideWithValue(const [_globex]),
    accountingArAgingProvider.overrideWithValue(const [_owed]),
    accountingApAgingProvider.overrideWithValue(const [_owed]),
    accountingJournalProvider.overrideWithValue(const []),
    accountingLiquidBalancesProvider.overrideWithValue(const []),
    accountingDocumentsRepositoryProvider.overrideWithValue(
      FakeAccountingDocumentsRepository(documents: [_invoice, _bill]),
    ),
    // Without a branch the list's one-time party backfill stays off.
    partyBranchIdProvider.overrideWithValue(''),
    partyRepositoryProvider.overrideWithValue(FakePartyRepository()),
    booksVatPositionProvider.overrideWith((ref) async => null),
    billingUiProvider.overrideWith((ref) => billing),
    contactsUiProvider.overrideWith((ref) => contacts),
  ],
);

/// What the Books pages offer, and where it leads.
///
/// The lists name every button and menu item on purpose. Several pages once had
/// buttons that only said "sent" or "exported": one that comes back fails here.
void main() {
  testWidgets('Tax & VAT shows figures and cannot file them', (tester) async {
    await pumpBooks(
      tester,
      const AccountingTaxVatView(),
      overrides: [
        accountingVatProvider.overrideWithValue(
          const VatInfo(
            rate: 0.18,
            outputVat: 180,
            inputVat: 90,
            dueDate: '15 Nov 2026',
            totalSalesVatInclusive: 1180,
          ),
        ),
      ],
    );
    for (final text in [
      'VAT at 18% (Rwanda standard) · period Oct 2026',
      '1,180',
      '180',
      '(90)',
      '90',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expectReadOnly(tester);
  });

  testWidgets('Financial statements switch, without print or export', (
    tester,
  ) async {
    await _open(tester, const AccountingFinancialStatementsView());
    expect(buttonLabels(tester), isEmpty);
    for (final (tab, line) in [
      (booksEn.booksBalanceSheet, booksEn.booksTotalAssets),
      (booksEn.booksCashFlow, booksEn.booksNetChangeInCash),
      (booksEn.booksIncomeStatement, booksEn.booksNetRevenue),
    ]) {
      await tapAndSettle(tester, find.text(tab));
      expect(find.text(line), findsOneWidget);
    }
  });

  testWidgets('Audit trail filters by person, without export', (tester) async {
    AuditEntry by(String user, String target, AuditTone tone) => AuditEntry(
      id: target,
      ts: '1 Oct 2026',
      user: user,
      role: 'Admin',
      action: 'created',
      target: target,
      detail: 'Globex',
      iconName: 'Receipt',
      tone: tone,
    );
    await pumpBooks(
      tester,
      const AccountingAuditView(),
      overrides: [
        accountingJournalProvider.overrideWithValue(const []),
        persistedAuditLogProvider.overrideWith(
          (ref) => Stream.value([
            by('Ada', 'INV-7', AuditTone.green),
            by('Grace', 'BILL-4', AuditTone.blue),
          ]),
        ),
      ],
    );
    expect(buttonLabels(tester), [booksEn.booksAllUsers]);
    expect(find.text('INV-7'), findsOneWidget);
    expect(find.text('BILL-4'), findsOneWidget);

    await tapAndSettle(tester, find.text(booksEn.booksAllUsers));
    expect(menuLabels(tester), [booksEn.booksAllUsers, 'Ada', 'Grace']);
    await tapAndSettle(tester, find.text('Grace').last);
    expect(buttonLabels(tester), ['Grace']);
    expect(find.text('INV-7'), findsNothing);
    expect(find.text('BILL-4'), findsOneWidget);
  });

  group('Users & roles', () {
    testWidgets('names nothing that Books cannot do', (tester) async {
      await pumpBooks(tester, const AccountingRolesView());
      expectReadOnly(tester);
      expect(find.text(booksEn.booksCapClosePeriods), findsOneWidget);
      expect(
        find.textContaining(
          RegExp('invite|manage|control|file|RRA', caseSensitive: false),
        ),
        findsNothing,
      );
    });

    testWidgets('an empty team says so', (tester) async {
      await pumpBooks(
        tester,
        const AccountingRolesView(),
        overrides: [accountingTeamProvider.overrideWithValue(const [])],
      );
      expect(find.text(booksEn.booksNoTeamMembers), findsOneWidget);
      expectReadOnly(tester);
    });
  });

  for (final (kind, add) in [
    ('ar', booksEn.booksNewInvoice),
    ('ap', booksEn.booksNewBill),
  ]) {
    testWidgets('aging $kind offers one button', (tester) async {
      var taps = 0;
      await _open(
        tester,
        AccountingAgingView(kind: kind, onNewEntry: () => taps++),
      );
      expect(buttonLabels(tester), [add]);
      await tapAndSettle(tester, find.text(add));
      expect(taps, 1);
    });

    testWidgets('aging $kind colors the bar by age', (tester) async {
      await _open(tester, AccountingAgingView(kind: kind, onNewEntry: () {}));

      // All of `_owed` is 1-30 days late, so that color fills the whole bar.
      final late30 = find.byWidgetPredicate(
        (w) => w is ColoredBox && w.color == const Color(0xFF0EA5A4),
      );
      final bar = find.ancestor(of: late30, matching: find.byType(ClipRRect));
      expect(tester.getSize(bar.first).height, 16);
      expect(tester.getSize(late30), tester.getSize(bar.first));
    });
  }

  for (final (kind, page, doc, add, payInMenu, payInPreview) in [
    (
      DocKind.invoice,
      const AccountingInvoicesView(),
      _invoice,
      booksEn.booksNewInvoice,
      booksEn.booksRecordPayment,
      booksEn.booksRecordPayment,
    ),
    (
      DocKind.bill,
      const AccountingBillsView(),
      _bill,
      booksEn.booksNewBill,
      booksEn.booksPayThisBill,
      booksEn.booksPayBill,
    ),
  ]) {
    group('${kind.name}s', () {
      testWidgets('the list offers a new one', (tester) async {
        final container = await _open(tester, page);
        expect(buttonLabels(tester), [add]);
        await tapAndSettle(tester, find.text(add));
        final panel = container.read(billingUiProvider)!;
        expect((panel.kind, panel.editingNew), (kind, true));
      });

      testWidgets('a row opens, edits, pays or deletes', (tester) async {
        final container = await _open(tester, page);
        final menu = find.byType(PopupMenuButton<String>);
        BillingUiState panel() => container.read(billingUiProvider)!;

        await tapAndSettle(tester, menu);
        expect(menuLabels(tester), [
          booksEn.booksOpenPreview,
          booksEn.edit,
          payInMenu,
          booksEn.delete,
        ]);
        await tapAndSettle(tester, find.text(booksEn.booksOpenPreview));
        expect(panel().preview, doc);

        await tapAndSettle(tester, menu);
        await tapAndSettle(tester, find.text(booksEn.edit));
        expect(panel().editing, doc);

        await tapAndSettle(tester, menu);
        await tapAndSettle(tester, find.text(payInMenu));
        expect(panel().paying, doc);

        await tapAndSettle(tester, find.text(doc.id));
        expect(panel().preview, doc);
      });

      testWidgets('the preview edits or pays', (tester) async {
        for (final label in [booksEn.edit, payInPreview]) {
          final container = await _open(
            tester,
            const AccountingBillingPanelHost(),
            billing: BillingUiState(kind: kind, preview: doc),
          );
          expect(buttonLabels(tester), [booksEn.edit, payInPreview]);
          await tapAndSettle(tester, find.text(label));
          final panel = container.read(billingUiProvider)!;
          expect(label == booksEn.edit ? panel.editing : panel.paying, doc);
          await tester.pumpWidget(const SizedBox());
        }
      });
    });
  }

  for (final (isCustomer, addContact, add, doc, view, kind) in [
    (
      true,
      booksEn.booksNewCustomer,
      booksEn.booksNewInvoice,
      _invoice,
      AccountingView.invoices,
      DocKind.invoice,
    ),
    (
      false,
      booksEn.booksNewSupplier,
      booksEn.booksNewBill,
      _bill,
      AccountingView.bills,
      DocKind.bill,
    ),
  ]) {
    group(isCustomer ? 'customers' : 'suppliers', () {
      testWidgets('the list offers a new one', (tester) async {
        final container = await _open(
          tester,
          AccountingContactsView(isCustomer: isCustomer),
        );
        expect(buttonLabels(tester), [addContact]);
        await tapAndSettle(tester, find.text(addContact));
        final form = container.read(contactsUiProvider)!;
        expect((form.isCustomer, form.showCreateForm), (isCustomer, true));
      });

      testWidgets('a row can be viewed, called or deleted', (tester) async {
        final container = await _open(
          tester,
          AccountingContactsView(isCustomer: isCustomer),
        );
        await tapAndSettle(tester, find.byType(PopupMenuButton<String>));
        expect(menuLabels(tester), [
          booksEn.booksViewRecord,
          booksEn.booksCallContact,
          booksEn.delete,
        ]);
        await tapAndSettle(tester, find.text(booksEn.booksViewRecord));
        expect(container.read(contactsUiProvider)!.detailContact, _globex);
      });

      testWidgets('the drawer lists the documents and starts a new one', (
        tester,
      ) async {
        final container = await _open(
          tester,
          const AccountingContactsDrawerHost(),
          contacts: ContactsUiState(
            isCustomer: isCustomer,
            detailContact: _globex,
          ),
        );
        expect(find.text(doc.id), findsOneWidget);
        expect(buttonLabels(tester), [add]);
        await tapAndSettle(tester, find.text(add));
        final request = container.read(pendingDocEditorProvider)!;
        expect((request.kind, request.who), (kind, 'Globex'));
        expect(container.read(accountingViewProvider), view);
      });
    });
  }
}
