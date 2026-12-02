import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockKeyPad extends Mock implements KeyPadService {}

// flutter test test/rw_tax_purchase_code_optional_test.dart
//
// `ebms.purchase_code_required` (server-owned) off: a sale to a TIN is signed
// without the buyer's purchase code. saveSales then carries `custTin` and
// `prcOrdCd` as null and the TIN only in `receipt.custTin`, the shape
// data-connector sends for `purchaseCodeEnabled: false`.

ITransaction _sale({String? customerTin = '999941411'}) => ITransaction(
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
  customerId: 'cust-1',
  customerName: 'ACME Ltd',
  customerTin: customerTin,
);

Map<String, dynamic> _payload() => {
  'custNm': 'Walk-in',
  'receipt': <String, dynamic>{'custMblNo': '0788123456'},
};

void main() {
  late RWTax tax;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    tax = RWTax();
  });

  test('required (default): TIN, name and purchase code, as before', () {
    final json = tax.addFieldIfCondition(
      json: _payload(),
      transaction: _sale(),
      purchaseCode: '123456',
    );
    expect(json['custTin'], '999941411');
    expect(json['prcOrdCd'], '123456');
    expect(json['custNm'], 'ACME Ltd');
    expect(json['receipt']['custTin'], '999941411');
  });

  test('required without a code: buyer not attached, as before', () {
    final json = tax.addFieldIfCondition(
      json: _payload(),
      transaction: _sale(),
    );
    expect(json.containsKey('custTin'), isFalse);
    expect(json.containsKey('prcOrdCd'), isFalse);
    expect(json['receipt'].containsKey('custTin'), isFalse);
  });

  test('not required: custTin and prcOrdCd null, TIN only on the receipt', () {
    final json = tax.addFieldIfCondition(
      json: _payload(),
      transaction: _sale(),
      // A code left in the box by an old refund must not leak through.
      purchaseCode: '123456',
      purchaseCodeRequired: false,
    );
    expect(json.containsKey('custTin'), isTrue);
    expect(json['custTin'], isNull);
    expect(json.containsKey('prcOrdCd'), isTrue);
    expect(json['prcOrdCd'], isNull);
    expect(json['custNm'], 'ACME Ltd');
    expect(json['receipt']['custTin'], '999941411');
    expect(json['receipt']['custMblNo'], '0788123456');
  });

  test('not required without a TIN: nothing changes', () {
    for (final tin in [null, '']) {
      final json = tax.addFieldIfCondition(
        json: _payload(),
        transaction: _sale(customerTin: tin),
        purchaseCodeRequired: false,
      );
      expect(json.containsKey('custTin'), isFalse);
      expect(json.containsKey('prcOrdCd'), isFalse);
      expect(json['custNm'], 'Walk-in');
      expect(json['receipt'].containsKey('custTin'), isFalse);
    }
  });
}
