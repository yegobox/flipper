import 'dart:typed_data';

import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:receipt/print.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/receipt_signed_after_rra_test.dart
//
// Once RRA signs a copy or refund, nothing that fails on the till may look
// like an unsigned receipt: the cashier tries again and RRA signs another.
// A sale (NS) keeps failing as before.

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// RRA: signs every receipt as number 7 with [reply].
class _FakeTax extends Mock implements TaxApi {
  _FakeTax(this.reply);

  RwApiResponse reply;
  int calls = 0;

  @override
  Future<RwApiResponse> generateReceiptSignature({
    required ITransaction transaction,
    required String receiptType,
    String? purchaseCode,
    required String URI,
    required String salesSttsCd,
    int? originalInvoiceNumber,
    String? sarTyCd,
    String? custMblNo,
    required String customerName,
    Customer? customer,
    required DateTime timeToUser,
    List<TransactionItem>? preloadedItems,
    bool deferStockSync = false,
    RraSigningWatch? watch,
  }) async {
    calls++;
    return reply;
  }
}

/// The receipt printer: records each signature it prints, or fails.
class _FakePrint implements Print {
  final printedSignatures = <String?>[];
  Object? failure;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #print) {
      if (failure != null) return Future<void>.error(failure!);
      final args = invocation.namedArguments;
      printedSignatures.add(args[#receiptSignature] as String?);
      (args[#printCallback] as Function(Uint8List))(Uint8List.fromList([1]));
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

RwApiResponse _signed() => RwApiResponse(
  resultCd: '000',
  resultMsg: 'ok',
  usedInvcNo: 7,
  data: Data(
    rcptNo: 7,
    totRcptNo: 7,
    intrlData: 'COPY-INTRL',
    rcptSign: 'COPY-SIGN',
    sdcId: 'SDC',
    mrcNo: 'MRC',
    vsdcRcptPbctDate: '20261216120000',
  ),
);

ITransaction _sale({bool? isExpense = false}) => ITransaction(
  id: 'sale-1',
  branchId: 'b1',
  agentId: 'a1',
  status: COMPLETE,
  transactionType: 'Sale',
  receiptType: 'NS',
  paymentType: 'CASH',
  subTotal: 1000,
  cashReceived: 1000,
  customerChangeDue: 0,
  customerName: 'Buyer',
  invoiceNumber: 5,
  updatedAt: DateTime.now(),
  isIncome: true,
  isExpense: isExpense,
);

TransactionItem _line() => TransactionItem(
  name: 'Soap',
  qty: 1,
  price: 1000,
  prc: 1000,
  discount: 0,
  dcRt: 0,
  taxTyCd: 'B',
  ttCatCd: '1',
  itemTyCd: '2',
  itemCd: 'RW1',
  variantId: 'v1',
  transactionId: 'sale-1',
);

void main() {
  late _MockCapella capella;
  late _MockBox box;
  late _FakePrint printer;
  late _FakeTax tax;
  late List<ITransaction> addedRows;

  setUpAll(() {
    registerFallbackValue(_sale());
    registerFallbackValue(RwApiResponse(resultCd: '000', resultMsg: 'ok'));
    registerFallbackValue(DateTime(2026));
  });

  void stubCreateReceipt({Object? failure}) =>
      when(
        () => capella.createReceipt(
          signature: any(named: 'signature'),
          whenCreated: any(named: 'whenCreated'),
          transaction: any(named: 'transaction'),
          qrCode: any(named: 'qrCode'),
          receiptType: any(named: 'receiptType'),
          highestInvcNo: any(named: 'highestInvcNo'),
          invoiceNumber: any(named: 'invoiceNumber'),
          timeReceivedFromserver: any(named: 'timeReceivedFromserver'),
          skipDittoSync: any(named: 'skipDittoSync'),
        ),
      ).thenAnswer((_) async {
        if (failure != null) throw failure;
        return null;
      });

  void stubMarkedPrinted({Object? failure}) =>
      when(
        () => capella.updateTransaction(
          transactionId: any(named: 'transactionId'),
          receiptPrinted: true,
        ),
      ).thenAnswer((_) async {
        if (failure != null) throw failure;
      });

  void verifyCountersUpdated() => verify(
    () => capella.updateCounters(
      counters: any(named: 'counters'),
      receiptSignature: any(named: 'receiptSignature'),
      consumedInvcNo: 7,
    ),
  ).called(1);

  setUp(() async {
    await getIt.reset();
    capella = _MockCapella();
    box = _MockBox();
    printer = _FakePrint();
    tax = _FakeTax(_signed());
    addedRows = [];
    final strategy = _MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    getIt.registerSingleton<TaxApi>(tax);
    when(() => strategy.current).thenReturn(capella);
    when(() => strategy.getStrategy(any())).thenReturn(capella);

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.getUserLoggingEnabled()).thenReturn(false);
    when(() => box.customerTin()).thenReturn(null);
    when(() => box.customerName()).thenReturn(null);
    when(() => box.currentSaleCustomerPhoneNumber()).thenReturn(null);
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(null);
    when(() => box.isProformaMode()).thenReturn(false);
    when(() => box.isTrainingMode()).thenReturn(false);

    when(
      () => capella.getTransaction(branchId: 'b1', id: 'sale-1'),
    ).thenAnswer((_) async => _sale());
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
          invcNo: 6,
          businessId: 'biz',
          createdAt: DateTime.now(),
          lastTouched: DateTime.now(),
          receiptType: 'CS',
          bhfId: '00',
        ),
      ],
    );
    when(() => capella.ebm(branchId: 'b1')).thenAnswer(
      (_) async => Ebm(
        bhfId: '00',
        tinNumber: 123456789,
        dvcSrlNo: 'dvc',
        businessId: 'biz',
        branchId: 'b1',
        mrc: 'mrc',
        vatEnabled: true,
        taxServerUrl: 'http://vsdc/',
      ),
    );
    when(() => capella.getBusiness(businessId: 'biz')).thenAnswer(
      (_) async => Business(
        id: 'biz',
        name: 'Shop',
        serverId: 1,
        userId: '1',
        encryptionKey: 'k',
      ),
    );
    when(() => capella.activeBranch(branchId: 'b1')).thenAnswer(
      (_) async => Branch(id: 'b1', name: 'Main', businessId: 'biz'),
    );
    when(
      () => capella.transactionItems(
        branchId: any(named: 'branchId'),
        transactionId: any(named: 'transactionId'),
      ),
    ).thenAnswer((_) async => []);
    when(
      () => capella.addTransaction(transaction: any(named: 'transaction')),
    ).thenAnswer((inv) async {
      addedRows.add(inv.namedArguments[#transaction] as ITransaction);
      return null;
    });
    stubCreateReceipt();
    when(
      () => capella.getReceipt(transactionId: any(named: 'transactionId')),
    ).thenAnswer(
      (_) async => Receipt(
        branchId: 'b1',
        transactionId: 'sale-1',
        rcptNo: 7,
        totRcptNo: 7,
        rcptSign: 'COPY-SIGN',
        intrlData: 'COPY-INTRL',
        qrCode: 'QR',
        receiptType: '7/7',
        invcNo: 7,
        whenCreated: DateTime(2026, 12, 16, 12),
      ),
    );
    when(
      () => capella.updateCounters(
        counters: any(named: 'counters'),
        receiptSignature: any(named: 'receiptSignature'),
        consumedInvcNo: any(named: 'consumedInvcNo'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => capella.updateTransaction(
        transaction: any(named: 'transaction'),
        receiptType: any(named: 'receiptType'),
        sarNo: any(named: 'sarNo'),
        receiptNumber: any(named: 'receiptNumber'),
        totalReceiptNumber: any(named: 'totalReceiptNumber'),
        invoiceNumber: any(named: 'invoiceNumber'),
        isProformaMode: any(named: 'isProformaMode'),
        isTrainingMode: any(named: 'isTrainingMode'),
      ),
    ).thenAnswer((_) async {});
    for (final type in ['A', 'B', 'C', 'D', 'TT']) {
      when(
        () => capella.getByTaxType(taxtype: type),
      ).thenAnswer((_) => Configurations(taxType: type, taxPercentage: 18));
    }
    when(
      () => capella.getPaymentType(transactionId: any(named: 'transactionId')),
    ).thenAnswer((_) => <TransactionPaymentRecord>[]);
    stubMarkedPrinted();
  });

  tearDown(() async => getIt.reset());

  Future<ReceiptHandleResult> sign(String receiptType, {ITransaction? sale}) {
    final tx = sale ?? _sale();
    return TaxController<ITransaction>(
      object: tx,
      printer: printer,
    ).printReceipt(
      receiptType: receiptType,
      transaction: tx,
      salesSttsCd: '02',
      customerName: 'Buyer',
      originalInvoiceNumber: 5,
      transactionItems: [_line()],
      skipPresentation: true,
    );
  }

  group('a print failure', () {
    test('after RRA signed a copy reports it signed', () async {
      final cause = Exception('PathNotFoundException');
      printer.failure = cause;
      await expectLater(
        sign('CS'),
        throwsA(
          isA<ReceiptSignedNotPrintedException>()
              .having((e) => e.receiptType, 'receiptType', 'CS')
              .having((e) => e.cause, 'cause', same(cause))
              .having((e) => e.response.resultCd, 'resultCd', '000'),
        ),
      );
      expect(addedRows.single.receiptType, 'CS');
      expect(tax.calls, 1);
    });

    test('on a sale stays the original error', () async {
      final cause = StateError('printer gone');
      printer.failure = cause;
      await expectLater(sign('NS'), throwsA(same(cause)));
    });
  });

  test('a copy RRA refused is a plain failure and saves nothing', () async {
    tax.reply = RwApiResponse(resultCd: '910', resultMsg: 'refused');
    await expectLater(
      sign('CS'),
      throwsA(
        isA<Exception>().having(
          (e) => e,
          'not signed',
          isNot(isA<ReceiptSignedNotPrintedException>()),
        ),
      ),
    );
    expect(addedRows, isEmpty);
    expect(printer.printedSignatures, isEmpty);
  });

  group('saving a signed copy failing', () {
    test('still saves the rest, then reports it signed', () async {
      final cause = Exception('db locked');
      stubCreateReceipt(failure: cause);
      await expectLater(
        sign('CS'),
        throwsA(
          isA<ReceiptSignedNotPrintedException>()
              .having((e) => e.cause, 'cause', same(cause))
              .having((e) => e.receipt?.rcptSign, 'receipt', 'COPY-SIGN')
              .having((e) => e.receipt?.rcptNo, 'rcptNo', 7),
        ),
      );
      expect(addedRows.single.receiptType, 'CS');
      verifyCountersUpdated();
      expect(printer.printedSignatures, isEmpty);
    });

    test('a line that will not copy still writes the row', () async {
      when(
        () => capella.transactionItems(
          branchId: any(named: 'branchId'),
          transactionId: 'sale-1',
        ),
      ).thenThrow(Exception('lines unreadable'));
      await expectLater(
        sign('NR'),
        throwsA(isA<ReceiptSignedNotPrintedException>()),
      );
      expect(addedRows.single.receiptType, 'NR');
      verify(
        () => capella.createReceipt(
          signature: any(named: 'signature'),
          whenCreated: any(named: 'whenCreated'),
          transaction: any(named: 'transaction'),
          qrCode: any(named: 'qrCode'),
          receiptType: any(named: 'receiptType'),
          highestInvcNo: any(named: 'highestInvcNo'),
          invoiceNumber: any(named: 'invoiceNumber'),
          timeReceivedFromserver: any(named: 'timeReceivedFromserver'),
          skipDittoSync: any(named: 'skipDittoSync'),
        ),
      ).called(1);
      verifyCountersUpdated();
    });

    test('on a sale stays the original error', () async {
      final cause = StateError('db locked');
      stubCreateReceipt(failure: cause);
      await expectLater(sign('NS'), throwsA(same(cause)));
    });

    test('anything else failing is still reported signed', () async {
      final cause = StateError('box unreadable');
      when(() => box.currentSaleCustomerPhoneNumber()).thenThrow(cause);
      await expectLater(
        sign('CR'),
        throwsA(
          isA<ReceiptSignedNotPrintedException>()
              .having((e) => e.cause, 'cause', same(cause))
              .having((e) => e.receipt?.rcptSign, 'receipt', 'COPY-SIGN'),
        ),
      );
    });
  });

  test('a copy whose isExpense is unknown is still saved', () async {
    await sign('CS', sale: _sale(isExpense: null));
    expect(addedRows.single.receiptType, 'CS');
    expect(printer.printedSignatures, ['COPY-SIGN']);
  });

  group('marking a printed receipt printed failing', () {
    test('on a copy is not "did not print"', () async {
      stubMarkedPrinted(failure: Exception('db locked'));
      final result = await sign('CS');
      expect(result.response.resultCd, '000');
      expect(printer.printedSignatures, ['COPY-SIGN']);
    });

    test('on a sale stays the original error', () async {
      final cause = StateError('db locked');
      stubMarkedPrinted(failure: cause);
      await expectLater(sign('NS'), throwsA(same(cause)));
    });
  });

  test('Print again prints what RRA signed without signing again', () async {
    final receipt = Receipt(
      branchId: 'b1',
      transactionId: 'copy-1',
      rcptNo: 7,
      totRcptNo: 7,
      rcptSign: 'AGAIN-SIGN',
      qrCode: 'QR',
      receiptType: '7/7',
      invcNo: 7,
      whenCreated: DateTime(2026, 12, 16, 12),
    );
    await TaxController<ITransaction>(
      object: _sale(),
      printer: printer,
    ).handleReceipt(
      filterType: FilterType.CS,
      presentationOnly: true,
      signedResponse: _signed(),
      presentationReceiptForPdf: receipt,
      transactionItems: [_line()],
      skipPresentation: true,
    );
    expect(tax.calls, 0);
    expect(addedRows, isEmpty);
    expect(printer.printedSignatures, ['AGAIN-SIGN']);
  });
}
