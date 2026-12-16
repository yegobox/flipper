import 'package:flipper_dashboard/services/transaction_receipt_actions_service.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

// flutter test test/services/signed_receipt_for_row_test.dart
//
// Reprinting a copy or refund from Transaction Reports. Copies saved before
// receipts went under their own row stored their receipt under the sale,
// where it stayed only until the next copy replaced it.

class _MockDb extends Mock implements DatabaseSyncInterface {}

Receipt _receipt(String transactionId, int invcNo) => Receipt(
  branchId: 'b1',
  transactionId: transactionId,
  rcptNo: invcNo,
  totRcptNo: invcNo,
  rcptSign: 'SIGN-$invcNo',
  receiptType: '$invcNo/$invcNo',
  invcNo: invcNo,
);

ITransaction _copy({String? originalTransactionId = 'sale-1', int? invoice}) =>
    ITransaction(
      id: 'copy-1',
      agentId: 'a1',
      branchId: 'b1',
      status: COMPLETE,
      transactionType: 'CS',
      receiptType: 'CS',
      paymentType: 'CASH',
      subTotal: 1000,
      cashReceived: 1000,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 12, 16),
      isIncome: true,
      isExpense: false,
      originalTransactionId: originalTransactionId,
      invoiceNumber: invoice,
    );

void main() {
  late _MockDb db;
  late Map<String, Receipt> stored;

  setUp(() {
    db = _MockDb();
    stored = {};
    when(
      () => db.getReceipt(transactionId: any(named: 'transactionId')),
    ).thenAnswer(
      (inv) async => stored[inv.namedArguments[#transactionId] as String],
    );
  });

  test('a row with its own receipt uses it', () async {
    stored['copy-1'] = _receipt('copy-1', 9);
    stored['sale-1'] = _receipt('sale-1', 9);
    final r = await signedReceiptForRow(db, _copy(invoice: 9));
    expect(r?.transactionId, 'copy-1');
  });

  test(
    "an old copy uses the receipt under its sale when it is that copy's",
    () async {
      stored['sale-1'] = _receipt('sale-1', 9);
      final r = await signedReceiptForRow(db, _copy(invoice: 9));
      expect(r?.rcptSign, 'SIGN-9');
    },
  );

  test("an old copy never takes another receipt's signature", () async {
    stored['sale-1'] = _receipt('sale-1', 12);
    expect(await signedReceiptForRow(db, _copy(invoice: 9)), isNull);
  });

  test('a row with no sale or no invoice number has none', () async {
    stored['sale-1'] = _receipt('sale-1', 9);
    expect(
      await signedReceiptForRow(db, _copy(originalTransactionId: null)),
      isNull,
    );
    expect(await signedReceiptForRow(db, _copy(invoice: null)), isNull);
  });
}
