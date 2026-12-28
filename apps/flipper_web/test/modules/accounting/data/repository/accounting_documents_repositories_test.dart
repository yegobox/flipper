import 'dart:convert';

import 'package:flipper_accounting/bill_payments.dart' show BillBalance;
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_documents_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_documents_repository.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _doc = AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.sent,
  lines: [DocLine(desc: 'Rice', qty: 1, price: 10000)],
);
const _paid = BillBalance(total: 11800, paidLater: 11800);

class _Ditto extends Fake implements DittoService {
  Map<String, dynamic>? saved;

  @override
  Future<void> upsertAccountingDocument(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async => saved = data;
}

void main() {
  test('Ditto keeps what is paid with the document', () async {
    final store = _Ditto();
    await DittoAccountingDocumentsRepository(store).upsertDocument(
      businessId: 'biz',
      kind: DocKind.invoice,
      doc: _doc,
      paid: _paid,
    );
    expect(store.saved!['amount_paid'], 11800);
    expect(store.saved!['status'], 'paid');
  });

  test('Supabase has no columns for the amounts, only the status', () async {
    Object? body;
    final client = SupabaseClient(
      'https://books.test',
      'test-key',
      httpClient: MockClient((request) async {
        body = jsonDecode(request.body);
        return http.Response('', 201, request: request);
      }),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);
    await SupabaseAccountingDocumentsRepository(client).upsertDocument(
      businessId: 'biz',
      kind: DocKind.invoice,
      doc: _doc,
      paid: _paid,
    );
    final row = (body is List ? (body! as List).single : body) as Map;
    expect(row['status'], 'paid');
    expect(row.keys, isNot(contains('amount_paid')));
    expect(row.keys, isNot(contains('balance')));
  });
}
