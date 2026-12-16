import 'package:flipper_dashboard/services/sale_exchange_service.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_dashboard/widgets/receipt_signed_not_printed_dialog.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:talker_flutter/talker_flutter.dart';

// flutter test test/transaction_refund_print_failure_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// A copy or refund is signed with RRA before it prints. A print failure after
// that is not a failed receipt: trying again signed another one at RRA (one
// customer had eleven copies of one sale, and one sale refunded twice). A
// refund that RRA did not sign must leave the stock as it was.

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _NoExchanges extends SaleExchangeService {
  @override
  Future<bool> hasExchanges(ITransaction original) async => false;
}

ITransaction _sale(String receiptType) => ITransaction(
  id: 'txn-1',
  branchId: 'b1',
  status: COMPLETE,
  transactionType: 'Sale',
  receiptType: receiptType,
  paymentType: 'CASH',
  subTotal: 1000,
  cashReceived: 1000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  agentId: 'a1',
);

TransactionItem _line(String id, String variantId) => TransactionItem(
  id: id,
  name: 'Soap',
  qty: 2,
  price: 250,
  prc: 250,
  discount: 0,
  itemTyCd: '2',
  ttCatCd: 'B',
  variantId: variantId,
  transactionId: 'txn-1',
);

Variant _variant(String id, String stockId) =>
    Variant(id: id, name: 'Soap', branchId: 'b1', stockId: stockId);

final _signedReply = RwApiResponse(resultCd: '000', resultMsg: 'ok');

ReceiptSignedNotPrintedException _notPrinted(String type) =>
    ReceiptSignedNotPrintedException(
      receiptType: type,
      cause: Exception('cannot write Documents'),
      response: _signedReply,
    );

void main() {
  late _MockDb db;
  late _MockBox box;
  late List<FilterType> signed;
  late List<({ITransaction tx, ReceiptSignedNotPrintedException e})> reprints;

  /// Stock moves, by stock id, in the order they were written.
  late List<(String, double)> stockMoves;

  setUpAll(() {
    registerFallbackValue(_sale('NS'));
    registerFallbackValue(DateTime(2026));
  });

  void stubRefundMetadata({Object? failure}) {
    when(
      () => db.updateTransaction(
        transaction: any(named: 'transaction'),
        isRefunded: any(named: 'isRefunded'),
        status: any(named: 'status'),
        refundedAmount: any(named: 'refundedAmount'),
        refundReason: any(named: 'refundReason'),
        refundMethod: any(named: 'refundMethod'),
        updatedAt: any(named: 'updatedAt'),
        lastTouched: any(named: 'lastTouched'),
      ),
    ).thenAnswer((_) async {
      if (failure != null) throw failure;
    });
  }

  void verifyNotRefunded() => verifyNever(
    () => db.updateTransaction(
      transaction: any(named: 'transaction'),
      isRefunded: any(named: 'isRefunded'),
      status: any(named: 'status'),
      refundedAmount: any(named: 'refundedAmount'),
      refundReason: any(named: 'refundReason'),
      refundMethod: any(named: 'refundMethod'),
      updatedAt: any(named: 'updatedAt'),
      lastTouched: any(named: 'lastTouched'),
    ),
  );

  void verifyRefunded() => verify(
    () => db.updateTransaction(
      transaction: any(named: 'transaction'),
      isRefunded: true,
      status: 'refunded',
      refundedAmount: 1000,
      refundReason: any(named: 'refundReason'),
      refundMethod: any(named: 'refundMethod'),
      updatedAt: any(named: 'updatedAt'),
      lastTouched: any(named: 'lastTouched'),
    ),
  ).called(1);

  /// The sale has one line on [stockIds] each; writing [failOn] fails.
  void stubStock(List<String> stockIds, {String? failOn}) {
    final lines = [
      for (var i = 0; i < stockIds.length; i++) _line('l$i', 'v$i'),
    ];
    when(
      () => db.transactionItems(transactionId: 'txn-1'),
    ).thenAnswer((_) async => lines);
    for (var i = 0; i < stockIds.length; i++) {
      when(
        () => db.getVariant(id: 'v$i'),
      ).thenAnswer((_) async => _variant('v$i', stockIds[i]));
    }
    when(
      () => db.updateStock(
        stockId: any(named: 'stockId'),
        currentStock: any(named: 'currentStock'),
        appending: true,
      ),
    ).thenAnswer((inv) async {
      final stockId = inv.namedArguments[#stockId] as String;
      if (stockId == failOn) throw Exception('stock write failed');
      stockMoves.add((stockId, inv.namedArguments[#currentStock] as double));
    });
  }

  setUp(() async {
    await getIt.reset();
    db = _MockDb();
    box = _MockBox();
    signed = [];
    reprints = [];
    stockMoves = [];
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    stubRefundMetadata();
  });

  TransactionRefundService service(Object? failure) => TransactionRefundService(
    talker: Talker(),
    exchange: _NoExchanges(),
    signReceipt: (transaction, filterType) async {
      signed.add(filterType);
      if (failure != null) throw failure;
    },
    printSigned: (tx, e) async => reprints.add((tx: tx, e: e)),
  );

  group('Print copy', () {
    test('a printed copy reports printed', () async {
      final notPrinted = await service(
        null,
      ).handleReceiptCopy(transaction: _sale('TS'), filterType: FilterType.CS);
      expect(notPrinted, isNull);
      expect(signed, [FilterType.CS]);
    });

    test('a copy signed but not printed is not an error', () async {
      final e = _notPrinted('CS');
      final notPrinted = await service(
        e,
      ).handleReceiptCopy(transaction: _sale('TS'), filterType: FilterType.CS);
      expect(notPrinted, same(e));
      expect(signed, [FilterType.CS], reason: 'signed once, never again');
    });

    test('a copy RRA did not sign is still an error', () {
      expect(
        service(Exception('RRA down')).handleReceiptCopy(
          transaction: _sale('TS'),
          filterType: FilterType.CS,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('Print again prints what RRA signed and signs nothing', () async {
      final e = _notPrinted('CS');
      final sale = _sale('NS');
      await service(null).printSignedReceiptAgain(sale, e);
      expect(reprints.single.tx, same(sale));
      expect(reprints.single.e, same(e));
      expect(signed, isEmpty);
    });
  });

  group('legacy refund', () {
    test('signed but not printed still marks its sale refunded', () async {
      final e = _notPrinted('TR');
      final notPrinted = await service(e).executeLegacyFullRefund(
        transaction: _sale('TS'),
        refundAmount: 1000,
        receiptType: 'TR',
      );
      expect(notPrinted, same(e));
      verifyRefunded();
    });

    test('a training refund RRA did not sign leaves the sale', () async {
      await expectLater(
        service(Exception('RRA down')).executeLegacyFullRefund(
          transaction: _sale('TS'),
          refundAmount: 1000,
          receiptType: 'TR',
        ),
        throwsA(isA<Exception>()),
      );
      verifyNotRefunded();
    });

    test('an NR RRA refused takes back the stock it restored', () async {
      stubStock(['s1']);
      await expectLater(
        service(Exception('RRA refused')).executeLegacyFullRefund(
          transaction: _sale('NS'),
          refundAmount: 1000,
          receiptType: 'NR',
        ),
        throwsA(isA<Exception>()),
      );
      expect(stockMoves, [('s1', 2.0), ('s1', -2.0)]);
      verifyNotRefunded();
    });

    test('an NR signed but not printed keeps its stock', () async {
      stubStock(['s1']);
      final e = _notPrinted('NR');
      final notPrinted = await service(e).executeLegacyFullRefund(
        transaction: _sale('NS'),
        refundAmount: 1000,
        receiptType: 'NR',
      );
      expect(notPrinted, same(e));
      expect(stockMoves, [('s1', 2.0)]);
      verifyRefunded();
    });
  });

  group('refund with EBM on', () {
    Future<TransactionRefundResult> refund(Object? failure) =>
        service(failure).execute(
          request: TransactionRefundRequest(
            transaction: _sale('NS'),
            refundAmount: 1000,
            reason: '05',
            method: 'cash',
          ),
          ebmOn: true,
        );

    test('signed but not printed: refunded, stock kept, not printed', () async {
      stubStock(['s1']);
      final e = _notPrinted('NR');
      final result = await refund(e);
      expect(result.printed, isFalse);
      expect(result.notPrinted, same(e));
      expect(signed, [FilterType.NR]);
      expect(stockMoves, [('s1', 2.0)]);
      verifyRefunded();
    });

    test('printed: refunded and printed', () async {
      stubStock(['s1']);
      final result = await refund(null);
      expect(result.printed, isTrue);
      expect(stockMoves, [('s1', 2.0)]);
    });

    test('RRA refused: the stock is net unchanged', () async {
      stubStock(['s1', 's2']);
      await expectLater(refund(Exception('RRA refused')), throwsException);
      expect(stockMoves, [
        ('s1', 2.0),
        ('s2', 2.0),
        ('s2', -2.0),
        ('s1', -2.0),
      ]);
      verifyNotRefunded();
    });

    test('a stock write failing part way takes back the rest', () async {
      stubStock(['s1', 's2'], failOn: 's2');
      await expectLater(refund(null), throwsException);
      expect(stockMoves, [('s1', 2.0), ('s1', -2.0)]);
      expect(signed, isEmpty, reason: 'never signed without its stock');
    });
  });

  group('refund with EBM off', () {
    Future<TransactionRefundResult> refund() => service(null).execute(
      request: TransactionRefundRequest(
        transaction: _sale('NS'),
        refundAmount: 1000,
        reason: '05',
        method: 'cash',
      ),
      ebmOn: false,
    );

    test('the sale not marked refunded takes its stock back', () async {
      stubStock(['s1']);
      stubRefundMetadata(failure: Exception('db locked'));
      await expectLater(refund(), throwsException);
      expect(stockMoves, [('s1', 2.0), ('s1', -2.0)]);
      expect(signed, isEmpty);
    });

    test('a recorded refund keeps its stock', () async {
      stubStock(['s1']);
      final result = await refund();
      expect(result.printed, isTrue);
      expect(stockMoves, [('s1', 2.0)]);
    });
  });

  test('a stock take-back that fails is logged, not thrown', () async {
    when(
      () => db.updateStock(
        stockId: any(named: 'stockId'),
        currentStock: any(named: 'currentStock'),
        appending: true,
      ),
    ).thenThrow(Exception('stock write failed'));
    await service(null).undoStockRestore([(stockId: 's1', qty: 2)]);
  });

  test('each refund and copy type prints as its own filter', () {
    expect(filterTypeForReceiptType('CS'), FilterType.CS);
    expect(filterTypeForReceiptType('CR'), FilterType.CR);
    expect(filterTypeForReceiptType(' tr '), FilterType.TR);
    expect(filterTypeForReceiptType('NR'), FilterType.NR);
  });

  group('Print again dialog', () {
    Future<void> open(WidgetTester tester, Future<void> Function() print) =>
        tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showReceiptSignedNotPrintedDialog(
                  context,
                  printAgain: print,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );

    testWidgets('Print again prints once and closes', (tester) async {
      var prints = 0;
      await open(tester, () async => prints++);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Signed with RRA'), findsOneWidget);
      await tester.tap(find.text('Print again'));
      await tester.pumpAndSettle();
      expect(prints, 1);
      expect(find.text('Print again'), findsNothing);
    });

    testWidgets('a failed print stays open to try again', (tester) async {
      await open(tester, () async => throw Exception('no printer'));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Print again'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no printer'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Print again'), findsNothing);
    });
  });
}
