import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _MockKeyPad extends Mock implements KeyPadService {}

class _MockBox extends Mock implements LocalStorage {}

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

// flutter test test/rw_tax_purchase_code_optional_test.dart
//
// `ebms.purchase_code_required` (server-owned) off: a sale to a TIN is signed
// without the buyer's purchase code. saveSales then carries `custTin` and
// `prcOrdCd` as null and the TIN only in `receipt.custTin`, the shape
// data-connector sends for `purchaseCodeEnabled: false`.

ITransaction _sale({
  String? customerTin = '999941411',
  bool? purchaseCodeSkipped,
}) => ITransaction(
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
  purchaseCodeSkipped: purchaseCodeSkipped,
);

Ebm _ebm({bool? purchaseCodeRequired}) => Ebm(
  bhfId: '00',
  tinNumber: 999909695,
  dvcSrlNo: 'dvc',
  businessId: 'biz',
  branchId: 'b1',
  mrc: 'mrc',
  purchaseCodeRequired: purchaseCodeRequired,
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

  test('a phone saved as the TIN goes out like a walk-in', () {
    // Field report: receipt.custTin '783054874' (the buyer's phone) made RRA
    // answer 910 "Must be a valid TIN" on a training refund.
    for (final required in [true, false]) {
      final json = tax.addFieldIfCondition(
        json: _payload(),
        transaction: _sale(customerTin: '783054874'),
        purchaseCode: '123456',
        purchaseCodeRequired: required,
      );
      expect(json.containsKey('custTin'), isFalse, reason: 'req=$required');
      expect(json.containsKey('prcOrdCd'), isFalse, reason: 'req=$required');
      expect(
        json['receipt'].containsKey('custTin'),
        isFalse,
        reason: 'req=$required',
      );
    }
  });

  test('a TIN that is the customer\'s phone goes out like a walk-in', () {
    // Pay checks the live customer's phone and the sale's; saveSales checks
    // both too, so a TIN Pay treated as none never reaches RRA.
    final customer = Customer(
      id: 'cust-1',
      custNm: 'ACME Ltd',
      telNo: '+250112345678',
      branchId: 'b1',
      customerType: 'Individual',
    );
    final sale = _sale(customerTin: '112345678')..customerPhone = '0788000000';
    for (final required in [true, false]) {
      final json = tax.addFieldIfCondition(
        json: _payload(),
        transaction: sale,
        customer: customer,
        purchaseCode: '123456',
        purchaseCodeRequired: required,
      );
      expect(json.containsKey('custTin'), isFalse, reason: 'req=$required');
      expect(
        json['receipt'].containsKey('custTin'),
        isFalse,
        reason: 'req=$required',
      );
    }
  });

  group('purchaseCodeRequiredFor', () {
    test('a new or older sale follows the branch', () {
      expect(purchaseCodeRequiredFor(_sale(), _ebm()), isTrue);
      expect(
        purchaseCodeRequiredFor(_sale(), _ebm(purchaseCodeRequired: false)),
        isFalse,
      );
      expect(purchaseCodeRequiredFor(_sale(), null), isTrue);
    });

    test('a refund or copy follows how its sale was signed', () {
      // Sold receipt-only; the branch has since turned the code back on.
      expect(
        purchaseCodeRequiredFor(_sale(purchaseCodeSkipped: true), _ebm()),
        isFalse,
      );
      // Sold with the code; the branch has since turned it off.
      expect(
        purchaseCodeRequiredFor(
          _sale(purchaseCodeSkipped: false),
          _ebm(purchaseCodeRequired: false),
        ),
        isTrue,
      );
    });
  });

  group('purchaseCodeRequiredFor a training refund', () {
    test('never sends the code, whatever the sale or branch says', () {
      for (final skipped in [null, false, true]) {
        expect(
          purchaseCodeRequiredFor(
            _sale(purchaseCodeSkipped: skipped),
            _ebm(),
            receiptType: 'TR',
          ),
          isFalse,
          reason: 'purchaseCodeSkipped=$skipped',
        );
      }
    });

    test('a normal refund still follows the sale', () {
      expect(
        purchaseCodeRequiredFor(
          _sale(purchaseCodeSkipped: false),
          _ebm(purchaseCodeRequired: false),
          receiptType: 'NR',
        ),
        isTrue,
      );
    });
  });

  group('purchaseCodeRequiredFor a sale', () {
    test('a sale follows the branch now, not a shape a failed sign left', () {
      // A first attempt recorded "skipped" in memory, RRA failed, and the
      // branch has since turned the code back on: the retry asks for it.
      final retried = _sale(purchaseCodeSkipped: true);
      for (final type in ['NS', 'TS', 'PS']) {
        expect(
          purchaseCodeRequiredFor(retried, _ebm(), receiptType: type),
          isTrue,
        );
      }
      expect(
        purchaseCodeRequiredFor(
          _sale(purchaseCodeSkipped: false),
          _ebm(purchaseCodeRequired: false),
          receiptType: 'NS',
        ),
        isFalse,
      );
    });

    test('a refund or copy still follows the sale', () {
      for (final type in ['NR', 'CR', 'TR', 'CS']) {
        expect(
          purchaseCodeRequiredFor(
            _sale(purchaseCodeSkipped: true),
            _ebm(),
            receiptType: type,
          ),
          isFalse,
        );
      }
    });
  });

  group('recordPurchaseCodeShape', () {
    test('receipt-only TIN sale is recorded as skipped', () {
      final sale = _sale();
      recordPurchaseCodeShape(sale, purchaseCodeRequired: false);
      expect(sale.purchaseCodeSkipped, isTrue);
    });

    test('a sale sent with the code is recorded as not skipped', () {
      final sale = _sale();
      recordPurchaseCodeShape(
        sale,
        purchaseCodeRequired: true,
        purchaseCode: '123456',
      );
      expect(sale.purchaseCodeSkipped, isFalse);
    });

    test('no TIN, or no code to send, records nothing', () {
      final walkIn = _sale(customerTin: ' ');
      recordPurchaseCodeShape(walkIn, purchaseCodeRequired: false);
      expect(walkIn.purchaseCodeSkipped, isNull);

      final noCode = _sale();
      recordPurchaseCodeShape(noCode, purchaseCodeRequired: true);
      expect(noCode.purchaseCodeSkipped, isNull);
    });

    test('a TIN RRA would reject records nothing', () {
      // Sent as a walk-in by addFieldIfCondition, so no shape to remember,
      // with the branch off or a code left in the box.
      final phoneTin = _sale(customerTin: '783054874');
      recordPurchaseCodeShape(phoneTin, purchaseCodeRequired: false);
      expect(phoneTin.purchaseCodeSkipped, isNull);
      recordPurchaseCodeShape(
        phoneTin,
        purchaseCodeRequired: true,
        purchaseCode: '123456',
      );
      expect(phoneTin.purchaseCodeSkipped, isNull);

      final customersPhone = _sale(customerTin: '112345678');
      recordPurchaseCodeShape(
        customersPhone,
        purchaseCodeRequired: false,
        customer: Customer(
          id: 'cust-1',
          custNm: 'ACME Ltd',
          telNo: '0112345678',
          branchId: 'b1',
          customerType: 'Individual',
        ),
      );
      expect(customersPhone.purchaseCodeSkipped, isNull);
    });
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

  // #1055: the box keeps the code the last refund or copy stored. A sale
  // signed without a code (Cancel on the confirmation page or Payments) must
  // not send that other buyer's code to RRA.
  group('buildRequestData: the code a receipt sends', () {
    setUp(() {
      registerFallbackValue(Strategy.capella);
      final box = _MockBox();
      final capella = _MockCapella();
      final strategy = _MockSyncStrategy();
      getIt.registerSingleton<LocalStorage>(box);
      getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
      when(() => strategy.getStrategy(any())).thenReturn(capella);
      when(
        () => capella.getByTaxType(taxtype: any(named: 'taxtype')),
      ).thenAnswer((i) async {
        final type = i.namedArguments[#taxtype] as String;
        return Configurations(taxType: type, taxPercentage: 0);
      });
      when(() => box.getBranchId()).thenReturn('b1');
      when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
      when(() => box.pmtTyCd()).thenReturn('01');
      when(() => box.getRefundReason()).thenReturn(null);
      // An earlier refund's code, still in the box.
      when(() => box.purchaseCode()).thenReturn('654321');
    });

    Future<Map<String, dynamic>> build(
      String receiptType, {
      String? purchaseCode,
      bool? purchaseCodeRequired = true,
    }) => tax.buildRequestData(
      business: null,
      ebm: _ebm(purchaseCodeRequired: purchaseCodeRequired),
      highestInvcNo: 1,
      transaction: _sale(),
      date: '20261211120000',
      totalTaxable: 3000,
      taxTotals: const {'B': 3000},
      receiptCodes: const {'salesTyCd': 'N', 'rcptTyCd': 'S'},
      itemsList: const [],
      purchaseCode: purchaseCode,
      receiptType: receiptType,
      timeToUse: DateTime.utc(2026, 12, 11, 12),
      bhFId: '00',
      salesSttsCd: '02',
      customerName: 'ACME Ltd',
    );

    test('a sale without a code sends none, not the box\'s old one', () async {
      for (final type in ['NS', 'TS', 'PS']) {
        final json = await build(type);
        expect(json.containsKey('prcOrdCd'), isFalse, reason: type);
        expect(json.containsKey('custTin'), isFalse, reason: type);
      }
    });

    test('a sale sends the code typed for it', () async {
      final json = await build('NS', purchaseCode: '123456');
      expect(json['prcOrdCd'], '123456');
      expect(json['custTin'], '999941411');
    });

    test('a refund or copy still reads the code its dialog stored', () async {
      for (final type in ['NR', 'CS']) {
        final json = await build(type);
        expect(json['prcOrdCd'], '654321', reason: type);
      }
    });

    test('not required: no code, typed or stored', () async {
      final json = await build(
        'NS',
        purchaseCode: '123456',
        purchaseCodeRequired: false,
      );
      expect(json['prcOrdCd'], isNull);
      expect(json['receipt']['custTin'], '999941411');
    });
  });
}
