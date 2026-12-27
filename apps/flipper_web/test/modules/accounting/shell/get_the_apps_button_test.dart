import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_desktop_shell.dart';
import 'package:flipper_web/modules/accounting/widgets/expense_entry_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';

const _button = Key('app-downloads-fab');
const _card = Key('app-downloads-panel');

AccountingDocument _doc(DocStatus status) => AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: status,
  lines: const [DocLine(desc: 'Rice', qty: 1, price: 10000)],
  uuid: 'uuid-7',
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

/// Books on a laptop, with the "Get the apps" button as on the web.
Future<void> _open(WidgetTester tester, [Override? panel]) async {
  SharedPreferences.resetStatic();
  SharedPreferences.setMockInitialValues({});
  await pumpBooks(
    tester,
    const AccountingDesktopShell(offerApps: true),
    size: const Size(1366, 768),
    overrides: [
      accountingViewProvider.overrideWith((ref) => AccountingView.roles),
      accountingFiscalYearLabelProvider.overrideWithValue('FY 2026'),
      accountingCustomersProvider.overrideWithValue(const [_globex]),
      accountingSuppliersProvider.overrideWithValue(const [_globex]),
      accountingInvoicesProvider.overrideWithValue(const []),
      accountingBillsProvider.overrideWithValue(const []),
      accountingDocumentsRepositoryProvider.overrideWithValue(
        FakeAccountingDocumentsRepository(),
      ),
      accountingLiquidBalancesProvider.overrideWithValue(const []),
      pendingCountProvider.overrideWithValue(0),
      ?panel,
    ],
  );
}

Override _billing(BillingUiState state) =>
    billingUiProvider.overrideWith((ref) => state);

/// Books keeps Save and Pay in the corner where "Get the apps" floats.
void main() {
  testWidgets('floats on the page and opens the downloads', (tester) async {
    await _open(tester);
    await tapAndSettle(tester, find.byKey(_button));
    expect(find.byKey(_card), findsOneWidget);
  });

  for (final (name, panel, label) in [
    (
      'a paid invoice',
      _billing(
        BillingUiState(kind: DocKind.invoice, preview: _doc(DocStatus.paid)),
      ),
      booksEn.edit,
    ),
    (
      'an unpaid bill',
      _billing(
        BillingUiState(kind: DocKind.bill, preview: _doc(DocStatus.sent)),
      ),
      booksEn.booksPayBill,
    ),
    (
      'a payment',
      _billing(
        BillingUiState(kind: DocKind.invoice, paying: _doc(DocStatus.sent)),
      ),
      booksEn.booksRecordPayment,
    ),
    (
      'the invoice editor',
      _billing(
        BillingUiState(kind: DocKind.invoice, editing: _doc(DocStatus.sent)),
      ),
      booksEn.booksSaveAndPost,
    ),
    (
      'a new customer',
      contactsUiProvider.overrideWith(
        (ref) => const ContactsUiState(isCustomer: true, showCreateForm: true),
      ),
      booksEn.addCustomer,
    ),
    (
      'a recurring entry',
      recurringUiProvider.overrideWith(
        (ref) => const RecurringUiState(editingNew: true),
      ),
      booksEn.booksSaveSchedule,
    ),
    (
      'an expense',
      expenseUiProvider.overrideWith((ref) => true),
      booksEn.booksSubmitForApproval,
    ),
    (
      'a journal entry',
      composerOpenProvider.overrideWith((ref) => true),
      booksEn.booksSubmitForApproval,
    ),
  ]) {
    testWidgets('stays under $name, whose "$label" can be pressed', (
      tester,
    ) async {
      await _open(tester, panel);
      expect(find.byKey(_button), findsOneWidget);
      expect(find.byKey(_button).hitTestable(), findsNothing);
      final main = find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      );
      // Its right end, the first part to disappear.
      expect(main.hitTestable(at: const Alignment(0.9, 0)), findsOneWidget);
    });
  }
}
