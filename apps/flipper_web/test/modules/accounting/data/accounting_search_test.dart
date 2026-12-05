import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flutter_test/flutter_test.dart';

JournalEntry _entry(int i, {String memo = 'Sale'}) => JournalEntry(
  id: 'JE-$i',
  date: '2026-12-01',
  memo: memo,
  ref: 'R$i',
  status: JournalStatus.posted,
  src: 'pos',
  lines: const [],
);

Account _account(String code, String name) => Account(
  code: code,
  name: name,
  type: AccountType.asset,
  sub: 'Current assets',
  normal: AccountNormal.debit,
  bal: 0,
);

AccountingDocument _doc(String id, String who) => AccountingDocument(
  id: id,
  who: who,
  date: '2026-12-01',
  due: '2026-12-31',
  status: DocStatus.sent,
  lines: const [],
);

List<AccountingSearchResult> _search(
  String q, {
  List<JournalEntry> journal = const [],
  List<Account> accounts = const [],
  List<AccountingDocument> invoices = const [],
  List<AccountingDocument> bills = const [],
}) => searchAccounting(
  q,
  journal: journal,
  accounts: accounts,
  invoices: invoices,
  bills: bills,
);

AccountingContact _contact(String id, String name, {String phone = ''}) =>
    AccountingContact(
      id: id,
      name: name,
      contact: '',
      phone: phone,
      email: '',
      tin: '',
      since: '',
      terms: '',
      balance: 0,
      uuid: 'u-$id',
    );

void main() {
  test('finds customers and suppliers when given them', () {
    final r = searchAccounting(
      'mari',
      journal: const [],
      accounts: const [],
      invoices: const [],
      bills: const [],
      customers: [_contact('C-1', 'Mariko', phone: '0788')],
      suppliers: [_contact('S-1', 'Marie Ltd')],
    );
    expect(r.map((e) => e.kind), [
      AccountingSearchKind.customer,
      AccountingSearchKind.supplier,
    ]);
    expect(r.first.rowKey, 'u-C-1');
    expect(r.first.subtitle, 'Customer · 0788');
  });

  test('finds contacts by contact person, email, phone or TIN', () {
    AccountingContact person(
      String id, {
      String contact = '',
      String email = '',
      String phone = '',
      String tin = '',
    }) => AccountingContact(
      id: id,
      name: 'Person $id',
      contact: contact,
      phone: phone,
      email: email,
      tin: tin,
      since: '',
      terms: '',
      balance: 0,
    );
    List<AccountingSearchResult> find(String q) => searchAccounting(
      q,
      journal: const [],
      accounts: const [],
      invoices: const [],
      bills: const [],
      customers: [
        person('1', contact: 'Aline Uwase'),
        person('2', email: 'books@kivu.rw'),
        person('3', phone: '0788123'),
        person('4', tin: '101202303'),
      ],
    );

    final byContact = find('aline').single;
    expect(byContact.key, '1');
    // No uuid: the row is found by its id.
    expect(byContact.rowKey, '1');
    expect(byContact.subtitle, 'Customer');
    expect(find('kivu').single.subtitle, 'Customer · books@kivu.rw');
    expect(find('0788123').single.subtitle, 'Customer · 0788123');
    expect(find('101202').single.key, '4');
  });

  test('caps contacts per kind', () {
    final r = searchAccounting(
      'shop',
      journal: const [],
      accounts: const [],
      invoices: const [],
      bills: const [],
      suppliers: [for (var i = 0; i < 20; i++) _contact('S-$i', 'Shop $i')],
      perKind: 3,
    );
    expect(r.map((e) => e.kind), List.filled(3, AccountingSearchKind.supplier));
  });

  test('empty and one-character queries return nothing', () {
    final journal = [_entry(1)];
    expect(_search('', journal: journal), isEmpty);
    expect(_search('J', journal: journal), isEmpty);
  });

  test('matches each kind case-insensitively', () {
    final r = _search(
      'acme',
      journal: [_entry(1, memo: 'Paid ACME Ltd')],
      accounts: [_account('1020', 'Acme Bank')],
      invoices: [_doc('INV-1', 'Acme Ltd')],
      bills: [_doc('BILL-1', 'Other')],
    );
    expect(r.map((e) => e.kind).toSet(), {
      AccountingSearchKind.account,
      AccountingSearchKind.journal,
      AccountingSearchKind.invoice,
    });
  });

  test('matches an entry number', () {
    final r = _search('je-1047', journal: [_entry(1046), _entry(1047)]);
    expect(r.single.key, 'JE-1047');
  });

  test('caps results per kind', () {
    final r = _search(
      'sale',
      journal: [for (var i = 0; i < 100; i++) _entry(i)],
    );
    expect(r.length, accountingSearchPerKind);
  });

  test('a zero per-kind limit returns nothing', () {
    final r = searchAccounting(
      'acme',
      journal: [_entry(1, memo: 'Acme sale')],
      accounts: [_account('1010', 'Acme Bank')],
      invoices: [_doc('INV-1', 'Acme')],
      bills: [_doc('BILL-1', 'Acme')],
      perKind: 0,
    );
    expect(r, isEmpty);
  });

  test('a miss over 5,000 rows is fast', () {
    final journal = [for (var i = 0; i < 5000; i++) _entry(i)];
    final sw = Stopwatch()..start();
    final r = _search('zzzzzz', journal: journal);
    sw.stop();
    expect(r, isEmpty);
    expect(sw.elapsedMilliseconds, lessThan(100));
  });
}
