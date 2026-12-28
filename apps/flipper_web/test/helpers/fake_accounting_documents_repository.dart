import 'dart:async';

import 'package:flipper_accounting/bill_payments.dart' show BillBalance;
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/mapper/document_row_mapper.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_documents_repository.dart';

class FakeAccountingDocumentsRepository
    implements AccountingDocumentsRepository {
  FakeAccountingDocumentsRepository({
    List<AccountingDocument>? documents,
    List<AccountingContact>? customerContacts,
    List<AccountingContact>? supplierContacts,
  }) : _documents = documents ?? [],
       _customerContacts = customerContacts ?? [],
       _supplierContacts = supplierContacts ?? [];

  final List<AccountingDocument> _documents;
  final List<AccountingContact> _customerContacts;
  final List<AccountingContact> _supplierContacts;

  List<AccountingContact> contactsFor({required bool isCustomer}) =>
      List.unmodifiable(isCustomer ? _customerContacts : _supplierContacts);

  @override
  Stream<List<AccountingDocument>> watchDocuments({
    required String businessId,
    required DocKind kind,
  }) {
    return Stream.value(List<AccountingDocument>.from(_documents));
  }

  @override
  Future<void> upsertDocument({
    required String businessId,
    required DocKind kind,
    required AccountingDocument doc,
    BillBalance? paid,
  }) async {
    // Through the stored row, so a test sees what a reload would give.
    final row = DocumentRowMapper.documentToRow(
      businessId: businessId,
      kind: kind,
      doc: doc,
      id: doc.uuid ?? doc.id,
      paid: paid,
    );
    final stored = _documents.where((d) => d.id == doc.id).firstOrNull;
    _documents.removeWhere((d) => d.id == doc.id);
    _documents.add(
      DocumentRowMapper.documentFromRow({
        // Like the stores: what was paid stays unless it is written.
        'amount_paid': stored?.amountPaid,
        'paid_upfront': stored?.paidUpfront,
        ...row,
      }),
    );
  }

  AccountingDocument document(String id) =>
      _documents.singleWhere((d) => d.id == id);

  @override
  Future<void> deleteDocument({
    required String businessId,
    required DocKind kind,
    required String docNumber,
    String? docId,
  }) async {
    _documents.removeWhere(
      (d) => docId != null ? d.uuid == docId : d.id == docNumber,
    );
  }

  @override
  Stream<List<AccountingContact>> watchContacts({
    required String businessId,
    required bool isCustomer,
  }) {
    return Stream.value(contactsFor(isCustomer: isCustomer));
  }

  @override
  Future<void> upsertContact({
    required String businessId,
    required bool isCustomer,
    required AccountingContact contact,
  }) async {
    final list = isCustomer ? _customerContacts : _supplierContacts;
    list.removeWhere((c) => c.id == contact.id);
    list.add(contact);
  }

  @override
  Future<void> deleteContact({
    required String businessId,
    required String contactId,
  }) async {
    _customerContacts.removeWhere((c) => c.uuid == contactId);
    _supplierContacts.removeWhere((c) => c.uuid == contactId);
  }
}
