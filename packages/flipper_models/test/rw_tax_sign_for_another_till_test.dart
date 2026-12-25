import 'package:dio/dio.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/rw_tax_sign_for_another_till_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true
//
// Signing another till's receipt read, and cleared, the customer and refund
// reason of whoever this computer was serving.

class _Box extends Mock implements LocalStorage {}

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _KeyPad extends Mock implements KeyPadService {}

/// Answers saveSales with [status] and [reply], and keeps what was sent.
class _Tax extends RWTax {
  int status = 200;
  Map<String, dynamic> reply = {'resultCd': '000', 'resultMsg': 'ok'};
  Map<String, dynamic>? sent;

  @override
  Future<Response> sendPostRequest(
    String baseUrl,
    Map<String, dynamic>? data, {
    Duration sendTimeout = const Duration(seconds: 1),
    Duration receiveTimeout = const Duration(seconds: 1),
  }) async {
    sent = data;
    return Response(
      requestOptions: RequestOptions(path: baseUrl),
      statusCode: status,
      data: reply,
    );
  }
}

void main() {
  late _Box box;
  late _Tax tax;

  setUp(() async {
    await getIt.reset();
    registerFallbackValue(Strategy.capella);
    box = _Box();
    final capella = _Capella();
    final strategies = _Strategies();
    getIt.registerSingleton<KeyPadService>(_KeyPad());
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(() => strategies.getStrategy(any())).thenReturn(capella);
    when(() => strategies.current).thenReturn(capella);
    tax = _Tax();

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.customerName()).thenReturn('Somebody Else');
    when(() => box.getRefundReason()).thenReturn('99');
    when(() => box.pmtTyCd()).thenReturn('99');
    when(() => box.purchaseCode()).thenReturn('999999');
    when(
      () => box.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(() => box.remove(key: any(named: 'key'))).thenAnswer((_) async {});

    when(
      () => capella.getBusiness(businessId: 'biz'),
    ).thenAnswer((_) async => null);
    when(() => capella.activeBranch(branchId: 'b1')).thenAnswer(
      (_) async => Branch(id: 'b1', name: 'Main', businessId: 'biz'),
    );
    when(() => capella.ebm(branchId: 'b1')).thenAnswer(
      (_) async => Ebm(
        bhfId: '00',
        tinNumber: 999909695,
        dvcSrlNo: 'dvc',
        businessId: 'biz',
        branchId: 'b1',
        mrc: 'mrc',
      ),
    );
    when(() => capella.getByTaxType(taxtype: any(named: 'taxtype'))).thenAnswer(
      (i) => Configurations(
        taxType: i.namedArguments[#taxtype] as String,
        taxPercentage: 18,
      ),
    );
    when(
      () => capella.getCounters(
        branchId: 'b1',
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => [
        brick.Counter(
          branchId: 'b1',
          curRcptNo: 6,
          totRcptNo: 6,
          invcNo: 7,
          businessId: 'biz',
          createdAt: DateTime.now(),
          lastTouched: DateTime.now(),
          receiptType: 'NR',
          bhfId: '00',
        ),
      ],
    );
  });
  tearDown(getIt.reset);

  Future<RwApiResponse> refund({RraSigningWatch? watch}) =>
      tax.generateReceiptSignature(
        transaction: ITransaction(
          id: 'sale-1',
          branchId: 'b1',
          agentId: 'a1',
          status: 'completed',
          transactionType: 'sale',
          paymentType: 'CASH',
          cashReceived: 1000,
          customerChangeDue: 0,
          updatedAt: DateTime.utc(2026, 12, 25),
          isIncome: true,
          isExpense: false,
          subTotal: 1000,
        ),
        receiptType: 'NR',
        timeToUser: DateTime(2026, 12, 25, 8),
        URI: 'http://vsdc/',
        salesSttsCd: '05',
        originalInvoiceNumber: 5,
        customerName: '',
        preloadedItems: [
          TransactionItem(
            name: 'Soap',
            qty: 1,
            price: 1000,
            prc: 1000,
            discount: 0,
            dcRt: 0,
            taxTyCd: 'B',
            ttCatCd: 'B',
            itemTyCd: '2',
            itemCd: 'RW1',
          ),
        ],
        deferStockSync: true,
        watch: watch,
      );

  void neverTouchedTheBox() {
    verifyNever(() => box.remove(key: any(named: 'key')));
    verifyNever(
      () => box.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    );
  }

  test("another till's refund carries its own reason and tender, and leaves "
      'the customer being served here alone', () async {
    final reply = await TillFallbacks.runForJob(
      const TillFallbacks(refundReason: '06', paymentTypeCode: '02'),
      refund,
    );
    expect(reply.usedInvcNo, 7);
    expect(tax.sent!['rfdRsnCd'], '06');
    expect(tax.sent!['pmtTyCd'], '02');
    expect(tax.sent!['orgInvcNo'], 5);
    expect('${tax.sent}', isNot(contains('Somebody Else')));
    neverTouchedTheBox();
  });

  test('its own refund reads and clears this till as before', () async {
    await refund();
    expect(tax.sent!['rfdRsnCd'], '99');
    verify(() => box.remove(key: 'customerTin')).called(1);
    verify(
      () => box.writeBool(key: 'transactionInProgress', value: false),
    ).called(1);
  });

  test('an answer that says nothing may still have been signed', () async {
    tax.status = 204;
    await expectLater(refund(), throwsA(isA<RequestOutcomeUnknownException>()));
    tax
      ..status = 200
      ..reply = {};
    await expectLater(refund(), throwsA(isA<RequestOutcomeUnknownException>()));
  });

  test('told before it is sent, and as soon as RRA signed, even if what '
      'follows fails', () async {
    final told = <String>[];
    // The next invoice number cannot be saved.
    var reads = 0;
    when(() => box.getBranchId()).thenAnswer((_) {
      if (told.contains('signed') && reads++ == 0) throw Exception('busy');
      return 'b1';
    });
    final watch = RraSigningWatch(
      beforeSend: () async => told.add(tax.sent == null ? 'before' : 'late'),
      onSigned: (r) async => told.add('signed'),
    );
    await expectLater(refund(watch: watch), throwsException);
    expect(told, ['before', 'signed']);
  });

  test('stopped before it is sent: RRA hears nothing', () async {
    await expectLater(
      refund(
        watch: RraSigningWatch(
          beforeSend: () async => throw StateError('branch left'),
          onSigned: (_) async {},
        ),
      ),
      throwsStateError,
    );
    expect(tax.sent, isNull);
  });

  test('a refusal is certain', () async {
    tax.reply = {'resultCd': '910', 'resultMsg': 'Must be a valid TIN'};
    await expectLater(
      refund(),
      throwsA(
        allOf(
          isException,
          isA<RequestRefusedException>(),
          predicate((e) => '$e'.contains('valid TIN')),
        ),
      ),
    );
  });

  test('refused, then the next try cannot be made ready: still a no', () async {
    tax.reply = {
      'resultCd': '910',
      'resultMsg': 'Invoice number already exists.',
    };
    var tries = 0;
    await expectLater(
      refund(
        watch: RraSigningWatch(
          beforeSend: () async {
            if (++tries > 1) throw StateError('store busy');
          },
          onSigned: (_) async {},
        ),
      ),
      throwsA(isA<RequestRefusedException>()),
    );
    expect(tries, 2);
  });

  test(
    'an invoice number RRA keeps refusing: a no the cashier can read',
    () async {
      tax.reply = {
        'resultCd': '910',
        'resultMsg': 'Invoice number already exists.',
      };
      var tries = 0;
      await expectLater(
        refund(
          watch: RraSigningWatch(
            beforeSend: () async => tries++,
            onSigned: (_) async {},
          ),
        ),
        throwsA(
          isA<RequestRefusedException>().having(
            (e) => '$e',
            'text',
            contains('contact support'),
          ),
        ),
      );
      expect(tries, 3);
    },
  );

  test("another till's stock report and buyer never name who is served "
      'here', () async {
    Future<void> report() => tax.saveStockItems(
      items: [
        TransactionItem(
          name: 'Soap',
          qty: 1,
          price: 1000,
          prc: 1000,
          discount: 0,
          dcRt: 0,
          taxTyCd: 'B',
          ttCatCd: 'B',
          itemTyCd: '2',
          itemCd: 'RW1',
        ),
      ],
      tinNumber: '999909695',
      bhFId: '00',
      customerName: ' ',
      sarTyCd: '11',
      totalSupplyPrice: 1000,
      totalvat: 152,
      totalAmount: 1000,
      remark: '',
      ocrnDt: DateTime(2026, 12, 25),
      sarNo: '7',
      includeCustomerFields: true,
      URI: 'http://vsdc/',
    );
    Map<String, dynamic> buyer() => tax.addFieldIfCondition(
      json: {'receipt': <String, dynamic>{}},
      transaction: ITransaction(
        id: 'sale-1',
        branchId: 'b1',
        agentId: 'a1',
        status: 'completed',
        transactionType: 'sale',
        paymentType: 'CASH',
        cashReceived: 1000,
        customerChangeDue: 0,
        updatedAt: DateTime.utc(2026, 12, 25),
        isIncome: true,
        isExpense: false,
        customerId: 'c1',
        customerTin: '123456789',
      ),
      purchaseCode: '123456',
    );

    await TillFallbacks.runForJob(
      const TillFallbacks(customerName: 'Their Buyer'),
      () async {
        await report();
        expect('${tax.sent}', contains('Their Buyer'));
        expect(buyer()['custNm'], 'Their Buyer');
      },
    );
    expect('${tax.sent}', isNot(contains('Somebody Else')));

    // Its own sale still falls back to its own till.
    await report();
    expect('${tax.sent}', contains('Somebody Else'));
    expect(buyer()['custNm'], 'Somebody Else');
  });
}
