import 'package:flipper_dashboard/services/sale_exchange_intent.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/sale_exchange_intent_purchase_code_test.dart
//
// An unfinished exchange is kept on disk and resumed later. Its return leg
// must still be signed the way the sale was (receipt-only TIN or with the
// purchase code), so the saved return keeps `purchaseCodeSkipped`.

ITransaction _return({bool? purchaseCodeSkipped}) => ITransaction(
  id: 'ret-1',
  branchId: 'b1',
  agentId: 'agent-1',
  status: 'parked',
  transactionType: 'sale',
  receiptType: 'NR',
  paymentType: 'CASH',
  cashReceived: 1000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 2),
  isIncome: true,
  isExpense: false,
  subTotal: 1000,
  exchangeId: 'x1',
  customerTin: '999941411',
  purchaseCodeSkipped: purchaseCodeSkipped,
);

void main() {
  for (final value in [true, false, null]) {
    test('a saved return keeps purchaseCodeSkipped = $value', () {
      final json = SaleExchangeIntent.returnToJson(
        _return(purchaseCodeSkipped: value),
      );
      expect(json['purchaseCodeSkipped'], value);
      final back = SaleExchangeIntent.returnFromJson(json);
      expect(back.purchaseCodeSkipped, value);
      expect(back.customerTin, '999941411');
    });
  }
}
