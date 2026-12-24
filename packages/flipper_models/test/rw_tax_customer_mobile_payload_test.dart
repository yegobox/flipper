import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart' as odm;
import 'package:supabase_models/brick/repository/storage.dart';

class _MockKeyPad extends Mock implements KeyPadService {}

class _MockBox extends Mock implements LocalStorage {}

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

// flutter test test/rw_tax_customer_mobile_payload_test.dart
//
// RRA's VAT reward goes to the phone in `receipt.custMblNo`. Numbers typed as
// 788... went out without their 0 while the printed receipt showed it.

final _sale = ITransaction(
  id: 'txn-1',
  branchId: 'b1',
  agentId: 'agent-1',
  status: 'completed',
  transactionType: 'sale',
  paymentType: 'CASH',
  cashReceived: 1180,
  customerChangeDue: 0,
  subTotal: 1180,
  updatedAt: DateTime.utc(2026, 12, 24),
  isIncome: true,
  isExpense: false,
);

void main() {
  setUp(() async {
    await getIt.reset();
    final box = _MockBox();
    final capella = _MockCapella();
    final strategy = _MockSyncStrategy();
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.current).thenReturn(capella);
    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.pmtTyCd()).thenReturn('01');
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.getRefundReason()).thenReturn(null);
    when(() => capella.getByTaxType(taxtype: any(named: 'taxtype'))).thenAnswer(
      (call) async => odm.Configurations(
        taxType: call.namedArguments[#taxtype] as String,
        taxPercentage: call.namedArguments[#taxtype] == 'B' ? 18 : 0,
      ),
    );
  });

  Future<Map<String, dynamic>> payload(
    String? phone, {
    String receiptType = 'NS',
  }) => RWTax().buildRequestData(
    business: null,
    ebm: null,
    highestInvcNo: 7,
    transaction: _sale,
    date: '20261224120000',
    totalTaxable: 1180,
    taxTotals: {'B': 1180},
    receiptCodes: {'salesTyCd': 'N', 'rcptTyCd': 'S'},
    itemsList: [
      {'itemCd': 'RW1', 'taxTyCd': 'B'},
    ],
    receiptType: receiptType,
    timeToUse: DateTime.utc(2026, 12, 24, 12),
    bhFId: '00',
    salesSttsCd: '02',
    customerName: 'Buyer',
    custMblNo: phone,
  );

  String? sentPhone(Map<String, dynamic> json) =>
      (json['receipt'] as Map)['custMblNo'] as String?;

  test('sales and refunds send a Rwandan mobile with its 0', () async {
    for (final receiptType in ['NS', 'NR']) {
      for (final phone in ['788123456', '0788123456', '+250788123456']) {
        final json = await payload(phone, receiptType: receiptType);
        expect(sentPhone(json), '0788123456', reason: '$receiptType $phone');
      }
    }
  });

  test('a missing, empty or foreign phone goes out as it came in', () async {
    for (final phone in [null, '', '254712345678']) {
      expect(sentPhone(await payload(phone)), phone);
    }
  });

  test('the phone form changes nothing else in the request', () async {
    final typed = await payload('788123456');
    final other = await payload('254712345678');
    (typed['receipt'] as Map).remove('custMblNo');
    (other['receipt'] as Map).remove('custMblNo');
    expect(typed, other);
  });
}
