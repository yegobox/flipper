import 'dart:async';
import 'dart:io';

import 'package:flipper_dashboard/services/stored_receipt_loader.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// flutter test test/services/stored_receipt_loader_test.dart

ITransaction _sale() => ITransaction(
  branchId: 'b1',
  status: 'completed',
  transactionType: 'sale',
  paymentType: 'Cash',
  subTotal: 4000,
  cashReceived: 4000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  agentId: 'c1',
  receiptFileName: 'receipt-old.pdf',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('stored_receipt_test');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('a download that never answers gives up within the budget', () async {
    final never = Completer<void>();
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) =>
          never.future,
      tempDir: () async => temp,
      remoteBudget: const Duration(milliseconds: 50),
    );

    final watch = Stopwatch()..start();
    final stored = await loader.load(_sale());
    watch.stop();

    // null lets Print build a copy on the device right away.
    expect(stored, isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a download that answers in time returns the signed PDF', () async {
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        expect(branchId, 'b1');
        expect(name, 'receipt-old.pdf');
        await dest.writeAsBytes([0x25, 0x50, 0x44, 0x46]);
      },
      tempDir: () async => temp,
    );

    final stored = await loader.load(_sale());

    expect(stored, isNotNull);
    expect(stored!.bytes, [0x25, 0x50, 0x44, 0x46]);
  });
}
