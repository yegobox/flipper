import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/views/desktop/contacts_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';
import '../../../helpers/fake_party_repository.dart';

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

void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    AccountingContact person = _globex,
    String branchId = '',
    ContactsUiState? ui,
    FakePartyRepository? parties,
  }) => pumpBooks(
    tester,
    child,
    overrides: [
      // Without a branch the list's one-time party backfill stays off.
      partyBranchIdProvider.overrideWithValue(branchId),
      partyRepositoryProvider.overrideWithValue(
        parties ?? FakePartyRepository(),
      ),
      accountingDocumentsRepositoryProvider.overrideWithValue(
        FakeAccountingDocumentsRepository(),
      ),
      accountingCustomersProvider.overrideWithValue([person]),
      accountingSuppliersProvider.overrideWithValue([person]),
      accountingInvoicesProvider.overrideWithValue(const []),
      accountingBillsProvider.overrideWithValue(const []),
      contactsUiProvider.overrideWith((ref) => ui),
    ],
  );

  Future<void> rowAction(
    WidgetTester tester,
    String label, {
    AccountingContact person = _globex,
  }) async {
    await pump(
      tester,
      const AccountingContactsView(isCustomer: true),
      person: person,
    );
    await tapAndSettle(tester, find.byType(PopupMenuButton<String>).last);
    await tapAndSettle(tester, find.text(label).last);
  }

  testWidgets('sending a statement names where it went', (tester) async {
    await rowAction(tester, booksEn.booksSendStatement);
    expectMessage(
      tester,
      booksEn.booksStatementSent,
      detail: 'Globex · ada@globex.test',
    );
  });

  testWidgets('calling shows the number', (tester) async {
    await rowAction(tester, booksEn.booksCallContact);
    expectMessage(
      tester,
      'Ada',
      detail: '0780000000',
      tone: FlipperMessageTone.info,
    );
  });

  testWidgets('deleting a shared contact, once confirmed', (tester) async {
    await rowAction(tester, booksEn.delete);
    expect(find.byType(SnackBar), findsNothing);
    await tapAndSettle(tester, find.text(booksEn.booksDeleteEverywhere));
    expectMessage(tester, booksEn.booksDeleted, detail: 'Globex');
  });

  testWidgets('the drawer sends a statement, by phone without an email', (
    tester,
  ) async {
    await pump(
      tester,
      const AccountingContactsDrawerHost(),
      ui: const ContactsUiState(
        isCustomer: true,
        detailContact: AccountingContact(
          id: 'C-2',
          name: 'Hooli',
          contact: 'Gavin',
          phone: '0781111111',
          email: '',
          tin: '',
          since: '',
          terms: '',
          balance: 0,
          uuid: 'uuid-2',
        ),
      ),
    );
    await tapAndSettle(tester, find.text(booksEn.booksSendStatement));
    expectMessage(
      tester,
      booksEn.booksStatementSent,
      detail: 'Hooli · 0781111111',
    );
  });

  for (final isCustomer in [true, false]) {
    testWidgets(isCustomer ? 'a new customer' : 'a new supplier', (
      tester,
    ) async {
      final parties = FakePartyRepository();
      await pump(
        tester,
        const AccountingContactsDrawerHost(),
        branchId: 'br-1',
        ui: ContactsUiState(isCustomer: isCustomer, showCreateForm: true),
        parties: parties,
      );
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'Initech');
      await tester.enterText(fields.at(1), 'Peter');
      await tester.enterText(fields.at(2), '0782222222');
      await tester.enterText(fields.at(3), 'peter@initech.test');
      await tester.pumpAndSettle();
      await tapAndSettle(
        tester,
        find.text(isCustomer ? booksEn.addCustomer : booksEn.booksAddSupplier),
      );
      expect(parties.parties.single.name, 'Initech');
      expectMessage(
        tester,
        isCustomer ? booksEn.booksCustomerAdded : booksEn.booksSupplierAdded,
        detail: 'Initech',
      );
    });
  }
}
