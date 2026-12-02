import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:talker_flutter/talker_flutter.dart';

// flutter test test/transaction_refund_purchase_code_test.dart
//
// Refunds and "Print copy" of a sale to a TIN ask for the buyer's purchase
// code, unless the branch's server-owned `ebms.purchase_code_required` is off.

ITransaction _sale({String? customerTin}) => ITransaction(
  id: 'txn-1',
  branchId: 'b1',
  agentId: 'agent-1',
  status: 'completed',
  transactionType: 'sale',
  paymentType: 'CASH',
  cashReceived: 3000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 2),
  isIncome: true,
  isExpense: false,
  subTotal: 3000,
  customerTin: customerTin,
);

TransactionRefundService _service({required bool required}) =>
    TransactionRefundService(
      talker: Talker(),
      purchaseCodeRequired: () async => required,
    );

void main() {
  test('a TIN sale asks for the code while the branch requires it', () async {
    expect(
      await _service(
        required: true,
      ).needsPurchaseCodeFor(_sale(customerTin: '999941411')),
      isTrue,
    );
  });

  test('a TIN sale never asks once the branch turned it off', () async {
    expect(
      await _service(
        required: false,
      ).needsPurchaseCodeFor(_sale(customerTin: '999941411')),
      isFalse,
    );
  });

  test('no TIN never asks, whatever the branch says', () async {
    for (final tin in [null, '', '  ']) {
      expect(
        await _service(
          required: true,
        ).needsPurchaseCodeFor(_sale(customerTin: tin)),
        isFalse,
      );
    }
  });
}
