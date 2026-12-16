import 'dart:io';
import 'dart:typed_data';

import 'package:flipper_dashboard/services/stored_receipt_loader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.documents);

  final String documents;

  @override
  Future<String?> getApplicationDocumentsPath() async => documents;
}

ITransaction _sale(String receiptFileName) => ITransaction(
  id: 'tx-1',
  branchId: 'branch-1',
  agentId: 'agent-1',
  status: 'complete',
  transactionType: 'Sale',
  subTotal: 1000,
  paymentType: 'CASH',
  cashReceived: 1000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16, 14, 30),
  isIncome: true,
  isExpense: false,
  receiptFileName: receiptFileName,
);

void main() {
  late Directory docs;
  late PathProviderPlatform original;
  const name = '20261216_143012_3f2a9c1e.pdf';

  setUp(() {
    docs = Directory.systemTemp.createTempSync('receipt_docs_');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(docs.path);
  });

  tearDown(() {
    PathProviderPlatform.instance = original;
    docs.deleteSync(recursive: true);
  });

  File write(List<String> parts, String text) {
    final file = File([docs.path, ...parts].join(Platform.pathSeparator));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(Uint8List.fromList(text.codeUnits));
    return file;
  }

  test('finds a receipt in Documents/Flipper/Receipts', () async {
    final file = write(['Flipper', 'Receipts', name], '%PDF-new');

    final stored = await StoredReceiptLoader().load(_sale(name));

    expect(stored?.localPath, file.path);
    expect(String.fromCharCodes(stored!.bytes), '%PDF-new');
  });

  test('still finds a receipt an older build saved in Documents', () async {
    final file = write([name], '%PDF-old');

    final stored = await StoredReceiptLoader().load(_sale(name));

    expect(stored?.localPath, file.path);
    expect(String.fromCharCodes(stored!.bytes), '%PDF-old');
  });

  test('prefers the receipts folder when both copies exist', () async {
    write([name], '%PDF-old');
    final file = write(['Flipper', 'Receipts', name], '%PDF-new');

    final stored = await StoredReceiptLoader().load(_sale(name));

    expect(stored?.localPath, file.path);
  });
}
