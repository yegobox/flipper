import 'package:flipper_accounting/bill_payments.dart' show BillBalance;
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_documents_repository.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Ditto extends Fake implements DittoService {
  final saved = <String, Map<String, dynamic>>{};

  @override
  Future<void> upsertAccountingDocument(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async => saved[docId] = data;

  @override
  Future<void> upsertAccountingContact(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async => saved[docId] = data;

  @override
  Stream<List<Map<String, dynamic>>> watchCollection(
    String collection,
    String query,
    Map<String, dynamic> arguments,
  ) => Stream.value(saved.values.toList());
}

void main() {
  test('Ditto keeps what is paid with the document', () async {
    final repo = DittoAccountingDocumentsRepository(_Ditto());
    Future<void> save(String number, {BillBalance? paid}) =>
        repo.upsertDocument(
          businessId: 'biz',
          kind: DocKind.invoice,
          doc: AccountingDocument(
            id: number,
            who: 'Globex',
            date: '1 Oct 2026',
            due: '31 Oct 2026',
            status: DocStatus.sent,
            lines: const [DocLine(desc: 'Rice', qty: 1, price: 10000)],
          ),
          paid: paid,
        );
    await save('INV-7', paid: const BillBalance(total: 11800, paidLater: 5000));
    await save('INV-8');

    final docs = await repo
        .watchDocuments(businessId: 'biz', kind: DocKind.invoice)
        .first;
    expect(docs.map((d) => (d.id, d.amountPaid)), [
      ('INV-8', 0),
      ('INV-7', 5000),
    ]);
  });

  test('Ditto lists contacts by name', () async {
    final repo = DittoAccountingDocumentsRepository(_Ditto());
    for (final name in ['Hooli', 'Globex']) {
      await repo.upsertContact(
        businessId: 'biz',
        isCustomer: true,
        contact: AccountingContact(
          id: name,
          name: name,
          contact: '',
          phone: '',
          email: '',
          tin: '',
          since: '',
          terms: '',
          balance: 0,
        ),
      );
    }
    final contacts = await repo
        .watchContacts(businessId: 'biz', isCustomer: true)
        .first;
    expect(contacts.map((c) => c.name), ['Globex', 'Hooli']);
  });
}
