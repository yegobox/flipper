import 'package:flipper_dashboard/services/sale_exchange_service.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:talker_flutter/talker_flutter.dart';

// flutter test test/transaction_refund_print_failure_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// A copy or refund is signed with RRA before it prints. A print failure after
// that is not a failed receipt: trying again signed another one at RRA (one
// customer had eleven copies of one sale, and one sale refunded twice).

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _NoExchanges extends SaleExchangeService {
  @override
  Future<bool> hasExchanges(ITransaction original) async => false;
}

ITransaction _training() => ITransaction(
  id: 'txn-1',
  branchId: 'b1',
  status: COMPLETE,
  transactionType: 'Sale',
  receiptType: 'TS',
  paymentType: 'CASH',
  subTotal: 1000,
  cashReceived: 1000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  agentId: 'a1',
);

void main() {
  late _MockDb db;
  late _MockBox box;
  late List<FilterType> signed;

  setUpAll(() {
    registerFallbackValue(_training());
    registerFallbackValue(DateTime(2026));
  });

  setUp(() async {
    await getIt.reset();
    db = _MockDb();
    box = _MockBox();
    signed = [];
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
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
    ).thenAnswer((_) async {});
  });

  TransactionRefundService service(Object? failure) => TransactionRefundService(
    talker: Talker(),
    exchange: _NoExchanges(),
    signReceipt: (transaction, filterType) async {
      signed.add(filterType);
      if (failure != null) throw failure;
    },
  );

  final notPrinted = ReceiptSignedNotPrintedException(
    receiptType: 'CS',
    cause: Exception('cannot write Documents'),
  );

  group('Print copy', () {
    test('a printed copy reports printed', () async {
      final printed = await service(
        null,
      ).handleReceiptCopy(transaction: _training(), filterType: FilterType.CS);
      expect(printed, isTrue);
      expect(signed, [FilterType.CS]);
    });

    test('a copy signed but not printed is not an error', () async {
      final printed = await service(
        notPrinted,
      ).handleReceiptCopy(transaction: _training(), filterType: FilterType.CS);
      expect(printed, isFalse);
      expect(signed, [FilterType.CS], reason: 'signed once, never again');
    });

    test('a copy RRA did not sign is still an error', () {
      expect(
        service(Exception('RRA down')).handleReceiptCopy(
          transaction: _training(),
          filterType: FilterType.CS,
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('refund', () {
    test(
      'a refund signed but not printed still marks its sale refunded',
      () async {
        final printed = await service(notPrinted).executeLegacyFullRefund(
          transaction: _training(),
          refundAmount: 1000,
          receiptType: 'TR',
        );
        expect(printed, isFalse);
        verify(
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
      },
    );

    test('a refund RRA did not sign leaves the sale as it was', () async {
      await expectLater(
        service(Exception('RRA down')).executeLegacyFullRefund(
          transaction: _training(),
          refundAmount: 1000,
          receiptType: 'TR',
        ),
        throwsA(isA<Exception>()),
      );
      verifyNever(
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
    });
  });
}
