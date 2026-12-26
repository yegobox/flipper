import 'dart:typed_data';

import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/print_elsewhere.dart';
import 'package:flipper_models/delegation/send_sale_to_another_computer.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:receipt/print.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/receipt_copy_own_receipt_test.dart
//
// A copy or refund is signed by RRA as a receipt of its own, saved as a new
// row. Its signature used to be stored under the sale's id, replacing the
// sale's own receipt (number, signature, QR) with the copy's, and its PDF
// replaced the sale's stored PDF.

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// RRA: signs every receipt as number 7, signature COPY-SIGN.
class _FakeTax extends Mock implements TaxApi {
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
    final reply = _signed();
    await watch?.onSigned(reply);
    return reply;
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

/// The receipt printer: records each printed signature and the id the PDF
/// is stored under.
class _FakePrint implements Print {
  final printedSignatures = <String?>[];
  final storedUnder = <String?>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #print) {
      final args = invocation.namedArguments;
      printedSignatures.add(args[#receiptSignature] as String?);
      storedUnder.add(args[#storageTransactionId] as String?);
      (args[#printCallback] as Function(Uint8List))(Uint8List.fromList([1]));
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

class _FakeJobStore extends Fake implements DelegationJobStore {
  final sent = <DelegationJob>[];
  Object? failure;

  @override
  Future<void> sendToPrint(DelegationJob job) async {
    if (failure != null) throw failure!;
    sent.add(job);
  }
}

const _rowId = '6ba7b811-9dad-51d1-80b4-00c04fd430c8';

ITransaction _sale() => ITransaction(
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
  isExpense: false,
);

/// An item exchange's return: its own row, built by SaleExchangeService.
ITransaction _exchangeReturn() => ITransaction(
  id: 'ret-1',
  branchId: 'b1',
  agentId: 'a1',
  status: COMPLETE,
  transactionType: 'Sale',
  receiptType: 'NR',
  paymentType: 'CASH',
  subTotal: 400,
  cashReceived: 400,
  customerChangeDue: 0,
  customerName: 'Buyer',
  originalTransactionId: 'sale-1',
  exchangeId: 'ex-1',
  updatedAt: DateTime.now(),
  isIncome: true,
  isExpense: false,
);

final _line = TransactionItem(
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
);

Receipt _saleReceipt() => Receipt(
  branchId: 'b1',
  transactionId: 'sale-1',
  rcptNo: 5,
  totRcptNo: 5,
  rcptSign: 'SALE-SIGN',
  intrlData: 'SALE-INTRL',
  qrCode: 'SALE-QR',
  receiptType: '5/5',
  invcNo: 5,
  whenCreated: DateTime(2026, 12, 16, 9),
);

void main() {
  late _MockCapella capella;
  late _MockBox box;
  late _FakePrint printer;
  late _FakeTax tax;

  /// Stored receipts by transactionId, upserted like the real createReceipt.
  late Map<String, Receipt> receipts;
  late List<ITransaction> addedRows;

  /// What createReceipt does instead of storing, when set.
  Object? createFailure;
  bool createReturnsNull = false;

  setUpAll(() {
    registerFallbackValue(_sale());
    registerFallbackValue(RwApiResponse(resultCd: '000', resultMsg: 'ok'));
    registerFallbackValue(DateTime(2026));
  });

  setUp(() async {
    await getIt.reset();
    capella = _MockCapella();
    box = _MockBox();
    printer = _FakePrint();
    tax = _FakeTax();
    addedRows = [];
    createFailure = null;
    createReturnsNull = false;
    receipts = {'sale-1': _saleReceipt()};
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
      () => capella.getTransaction(
        branchId: 'b1',
        id: any(named: 'id'),
      ),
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
    ).thenAnswer((inv) async {
      if (createFailure != null) throw createFailure!;
      if (createReturnsNull) return null;
      final args = inv.namedArguments;
      final tx = args[#transaction] as ITransaction;
      final signature = args[#signature] as RwApiResponse;
      return receipts[tx.id] = Receipt(
        branchId: 'b1',
        transactionId: tx.id,
        rcptNo: signature.data?.rcptNo ?? 0,
        totRcptNo: signature.data?.totRcptNo ?? 0,
        rcptSign: signature.data?.rcptSign ?? '',
        intrlData: signature.data?.intrlData ?? '',
        qrCode: args[#qrCode] as String,
        receiptType: args[#receiptType] as String,
        invcNo: args[#highestInvcNo] as int,
        whenCreated: args[#whenCreated] as DateTime,
      );
    });
    when(
      () => capella.getReceipt(transactionId: any(named: 'transactionId')),
    ).thenAnswer(
      (inv) async => receipts[inv.namedArguments[#transactionId] as String],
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
    when(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        receiptPrinted: true,
      ),
    ).thenAnswer((_) async {});
  });

  tearDown(() async => getIt.reset());

  Future<ReceiptHandleResult> sign(
    String receiptType, {
    ITransaction? from,
    bool signOnly = false,
  }) {
    final tx = from ?? _sale();
    return TaxController<ITransaction>(
      object: tx,
      printer: printer,
    ).printReceipt(
      receiptType: receiptType,
      transaction: tx,
      salesSttsCd: receiptType.endsWith('R') ? '05' : '02',
      customerName: 'Buyer',
      originalInvoiceNumber: 5,
      transactionItems: [_line],
      skipPresentation: true,
      signOnly: signOnly,
    );
  }

  group('for another till', () {
    late List<String> lineIds;
    Future<void> forTill(
      String type, {
      Future<void> Function(RwApiResponse)? onSigned,
      RwApiResponse? alreadySigned,
    }) => TaxController<ITransaction>(object: _sale(), printer: printer)
        .generateRRAReceiptSignature(
          receiptType: type,
          transaction: _sale(),
          salesSttsCd: '02',
          customerName: 'Buyer',
          originalInvoiceNumber: 5,
          transactionItems: [_line],
          watch: onSigned == null
              ? null
              : RraSigningWatch(beforeSend: () async {}, onSigned: onSigned),
          alreadySigned: alreadySigned,
          signedRowId: _rowId,
        );

    setUp(() {
      registerFallbackValue(_line);
      lineIds = [];
      when(
        () => capella.addTransactionItem(
          transaction: any(named: 'transaction'),
          item: any(named: 'item'),
          ignoreForReport: any(named: 'ignoreForReport'),
          variation: any(named: 'variation'),
          partOfComposite: any(named: 'partOfComposite'),
          lastTouched: any(named: 'lastTouched'),
          discount: any(named: 'discount'),
          compositePrice: any(named: 'compositePrice'),
          quantity: any(named: 'quantity'),
          currentStock: any(named: 'currentStock'),
          name: any(named: 'name'),
          amountTotal: any(named: 'amountTotal'),
        ),
      ).thenAnswer((inv) async {
        lineIds.add((inv.namedArguments[#item] as TransactionItem).id);
      });
      when(
        () => capella.getVariant(id: any(named: 'id')),
      ).thenAnswer((_) async => null);
    });

    test('RRA\'s answer is reported before anything is saved', () async {
      final told = <int?>[];
      await forTill(
        'CS',
        onSigned: (reply) async {
          told.add(reply.usedInvcNo);
          expect(addedRows, isEmpty);
        },
      );
      expect(told, [7]);
      expect(addedRows.single.id, _rowId);
    });

    test('a copy made here takes the stored lines, each a new one, and the '
        'name this till has for a nameless sale', () async {
      when(() => box.customerName()).thenReturn('Walk-in Jo');
      when(
        () => capella.transactionItems(
          branchId: any(named: 'branchId'),
          transactionId: any(named: 'transactionId'),
        ),
      ).thenAnswer((_) async => [_line]);
      await sign('CS', from: _sale()..customerName = null);
      await sign('CS', from: _sale()..customerName = null);
      expect(addedRows.first.customerName, 'Walk-in Jo');
      expect(lineIds.toSet(), hasLength(2));
    });

    test('a nameless buyer is looked up', () async {
      final jo = Customer(
        id: 'c1',
        custNm: 'Jo',
        branchId: 'b1',
        customerType: 'Individual',
      );
      when(() => box.purchaseCode()).thenReturn(null);
      when(() => capella.customerById('c1')).thenAnswer((_) async => jo);
      final sale = _sale()
        ..customerId = 'c1'
        ..customerName = null;
      expect(await resolveCustomerForReceipt(transaction: sale), same(jo));
    });

    test('a receipt signed before a restart is saved without asking RRA, '
        'over the first try', () async {
      final told = <RwApiResponse>[];
      for (var i = 0; i < 2; i++) {
        await forTill(
          'NR',
          alreadySigned: _signed(),
          onSigned: (r) async => told.add(r),
        );
      }
      expect(tax.calls, 0);
      expect(told, isEmpty);
      expect(addedRows.map((r) => r.id), [_rowId, _rowId]);
      expect(receipts[_rowId]!.rcptSign, 'COPY-SIGN');
      // The sale's lines had not synced in, so the job's own are used.
      expect(lineIds, hasLength(2));
      expect(lineIds.toSet(), hasLength(1));
    });

    test('a line the first try saved is not added again', () async {
      await forTill('NR', alreadySigned: _signed(), onSigned: (_) async {});
      expect(lineIds, hasLength(1));
      when(
        () => capella.transactionItems(transactionId: _rowId),
      ).thenAnswer((_) async => [_line.copyWith(id: lineIds.single)]);
      await forTill('NR', alreadySigned: _signed(), onSigned: (_) async {});
      expect(lineIds, hasLength(1));
    });
  });

  test('sent to another computer: nothing is signed or laid out here, and '
      'the job says what this till would have used', () async {
    when(
      () => box.readBool(key: 'enableTransactionDelegation'),
    ).thenReturn(true);
    when(() => box.selectedDelegationDeviceId()).thenReturn('d1');
    when(() => box.isAutoPrintEnabled()).thenReturn(true);
    when(() => box.purchaseCode()).thenReturn('PC');
    when(() => box.getRefundReason()).thenReturn('06');
    when(() => box.pmtTyCd()).thenReturn('01');
    Map<String, dynamic>? sent;
    when(
      () => capella.createDelegation(
        transactionId: any(named: 'transactionId'),
        branchId: any(named: 'branchId'),
        receiptType: any(named: 'receiptType'),
        customerName: any(named: 'customerName'),
        customerTin: any(named: 'customerTin'),
        customerBhfId: any(named: 'customerBhfId'),
        isAutoPrint: any(named: 'isAutoPrint'),
        subTotal: any(named: 'subTotal'),
        paymentType: any(named: 'paymentType'),
        additionalData: any(named: 'additionalData'),
        selectedDelegationDeviceId: any(named: 'selectedDelegationDeviceId'),
      ),
    ).thenAnswer((inv) async {
      sent = inv.namedArguments[#additionalData] as Map<String, dynamic>;
    });

    final result = await sign('NR');

    expect(result.response.delegated, isTrue);
    expect(result.bytes, isNull);
    expect(tax.calls, 0);
    expect(printer.printedSignatures, isEmpty);
    expect(sent!['originalInvoiceNumber'], 5);
    expect(sent!['senderCompletesSale'], isTrue);
    expect(sent!['till'], {
      'customerName': null,
      'customerPhone': null,
      'customerTin': null,
      'purchaseCode': 'PC',
      'refundReason': '06',
      'paymentTypeCode': '01',
    });
  });

  group('set to print only on another computer', () {
    late _FakeJobStore store;
    late List<ReceiptSentAwayEvent> told;

    TaxController<ITransaction> controller(ITransaction sale) =>
        TaxController<ITransaction>(
          object: sale,
          printer: printer,
          printElsewhere: PrintElsewhere(store: store),
        );

    Future<ReceiptHandleResult> receipt(
      String type, {
      ITransaction? from,
      bool skipPresentation = false,
    }) {
      final sale = from ?? _sale();
      return controller(sale).printReceipt(
        receiptType: type,
        transaction: sale,
        salesSttsCd: type.endsWith('R') ? '05' : '02',
        customerName: 'Buyer',
        originalInvoiceNumber: 5,
        transactionItems: [_line],
        deferPresentation: true,
        skipPresentation: skipPresentation,
      );
    }

    setUp(() {
      store = _FakeJobStore();
      told = [];
      final events = EventBus().on<ReceiptSentAwayEvent>().listen(told.add);
      addTearDown(events.cancel);
      when(() => box.readString(key: 'delegationMode')).thenReturn('printOnly');
      when(() => box.selectedDelegationDeviceId()).thenReturn('d1');
      when(() => box.purchaseCode()).thenReturn(null);
      when(() => box.getRefundReason()).thenReturn(null);
      when(() => box.pmtTyCd()).thenReturn('01');
    });

    for (final type in ['NS', 'CS', 'NR']) {
      test('$type is signed here once, and only printed there', () async {
        final sale = _sale();
        final result = await receipt(type, from: sale);

        expect(tax.calls, 1);
        expect(result.response.delegated, isFalse);
        expect(result.bytes, isNull);
        expect(printer.printedSignatures, isEmpty);
        final job = store.sent.single;
        expect(job.isPrintOnly, isTrue);
        expect(job.receiptType, type);
        expect(job.doc['selectedDelegationDeviceId'], 'd1');
        expect(job.signedReply!.data!.rcptSign, 'COPY-SIGN');
        expect(job.signedReply!.usedInvcNo, 7);
        expect(job.receiptRowId, type == 'NS' ? 'sale-1' : addedRows.single.id);
        expect(sale.receiptPrinted, isTrue);
        await pumpEventQueue();
        expect(told.single.jobId, job.id);
        expect(told.single.toDeviceId, 'd1');
      });
    }

    test('a plain receipt goes without a signature', () async {
      final sale = _sale();
      final bytes = await controller(sale).buildNonFiscalReceiptPdfBytes(
        transaction: sale,
        transactionItems: [_line],
        deferPresentation: true,
      );
      expect(bytes, isNull);
      expect(tax.calls, 0);
      expect(store.sent.single.signedReply, isNull);
      expect(printer.printedSignatures, isEmpty);
    });

    test('an exchange, a digital receipt and a receipt another till sent '
        'here stay here', () async {
      await receipt('NR', from: _exchangeReturn());
      await receipt('NS', skipPresentation: true);
      await TillFallbacks.runForJob(const TillFallbacks(), () => receipt('NS'));
      expect(store.sent, isEmpty);
      expect(printer.printedSignatures, hasLength(3));
    });

    test('without a computer chosen it prints here', () async {
      when(() => box.selectedDelegationDeviceId()).thenReturn(null);
      await receipt('NS');
      expect(store.sent, isEmpty);
      expect(printer.printedSignatures, hasLength(1));
    });

    test('a sale that could not be sent is signed, not failed: the till is '
        'told and can send it again', () async {
      store.failure = StateError('Ditto is not open');
      final sale = _sale();
      final result = await receipt('NS', from: sale);
      expect(result.response.resultCd, '000');
      expect(sale.receiptPrinted, isNot(isTrue));
      await pumpEventQueue();
      expect(told.single.jobId, isNull);

      store.failure = null;
      // This till serves someone else by now.
      when(() => box.customerName()).thenReturn('Next Buyer');
      await told.single.sendAgain!();
      expect(store.sent.single.senderTill.customerName, isNot('Next Buyer'));
      expect(sale.receiptPrinted, isTrue);
      expect(store.sent, hasLength(1));
      expect(tax.calls, 1);
      await pumpEventQueue();
      expect(told.last.jobId, store.sent.single.id);
    });

    test('the till hears it is done once the receipt has gone', () async {
      var done = 0;
      final sale = _sale();
      await controller(sale).printReceipt(
        receiptType: 'NS',
        transaction: sale,
        salesSttsCd: '02',
        customerName: 'Buyer',
        transactionItems: [_line],
        deferPresentation: true,
        onSuccess: () => done++,
      );
      expect((store.sent.length, done), (1, 1));

      await controller(sale).buildNonFiscalReceiptPdfBytes(
        transaction: sale,
        transactionItems: [_line],
        deferPresentation: true,
        onSuccess: () => done++,
      );
      expect((store.sent.length, done), (2, 2));
    });

    test('without a store given it goes through Ditto; with Ditto not open '
        'the sale is told it was not sent', () async {
      final sale = _sale();
      final result =
          await TaxController<ITransaction>(
            object: sale,
            printer: printer,
          ).printReceipt(
            receiptType: 'NS',
            transaction: sale,
            salesSttsCd: '02',
            customerName: 'Buyer',
            transactionItems: [_line],
            deferPresentation: true,
          );
      expect(result.response.resultCd, '000');
      expect(sale.receiptPrinted, isNot(isTrue));
      expect(printer.printedSignatures, isEmpty);
      await pumpEventQueue();
      expect(told.single.jobId, isNull);
      expect(told.single.sendAgain, isNotNull);
    });

    test(
      'a receipt that went is not sent again when noting it fails',
      () async {
        await PrintElsewhere(store: store).send(
          toDeviceId: 'd1',
          transaction: _sale(),
          transactionItems: [_line],
          receiptType: 'NS',
          onSent: () async => throw StateError('disk full'),
        );
        expect(store.sent, hasLength(1));
        await pumpEventQueue();
        expect(told.single.jobId, store.sent.single.id);
        expect(told.single.sendAgain, isNull);
      },
    );

    test('a copy that could not be sent says signed, not printed', () async {
      store.failure = StateError('Ditto is not open');
      await expectLater(
        receipt('CS'),
        throwsA(isA<ReceiptSignedNotPrintedException>()),
      );
      await pumpEventQueue();
      expect(told, isEmpty, reason: 'its screen offers Print again');
    });
  });

  test('sending says when it is done, and never sends an empty sale', () async {
    when(() => box.purchaseCode()).thenReturn('PC');
    when(() => box.getRefundReason()).thenReturn('06');
    when(() => box.pmtTyCd()).thenReturn('01');
    when(() => box.selectedDelegationDeviceId()).thenReturn('d1');
    when(() => box.isAutoPrintEnabled()).thenReturn(true);
    var sent = 0;
    when(
      () => capella.createDelegation(
        transactionId: any(named: 'transactionId'),
        branchId: any(named: 'branchId'),
        receiptType: any(named: 'receiptType'),
        customerName: any(named: 'customerName'),
        customerTin: any(named: 'customerTin'),
        customerBhfId: any(named: 'customerBhfId'),
        isAutoPrint: any(named: 'isAutoPrint'),
        subTotal: any(named: 'subTotal'),
        paymentType: any(named: 'paymentType'),
        additionalData: any(named: 'additionalData'),
        selectedDelegationDeviceId: any(named: 'selectedDelegationDeviceId'),
      ),
    ).thenAnswer((_) async => sent++);
    var done = 0;
    Future<void> send(List<TransactionItem> lines) => sendSaleToAnotherComputer(
      transaction: _sale(),
      receiptType: 'NS',
      salesSttsCd: '02',
      transactionItems: lines,
      skiGenerateRRAReceiptSignature: false,
      onSuccess: () => done++,
    );
    await send([_line]);
    expect((sent, done), (1, 1));
    await expectLater(send(const []), throwsException);
    expect((sent, done), (1, 1));
  });

  for (final type in ['CS', 'CR', 'NR', 'TR']) {
    test(
      '$type keeps the sale receipt and prints and stores its own',
      () async {
        await sign(type);

        // The sale's own receipt is untouched.
        expect(receipts['sale-1']!.rcptSign, 'SALE-SIGN');
        expect(receipts['sale-1']!.rcptNo, 5);

        // The signature is stored under the new row of its own.
        final row = addedRows.single;
        expect(row.receiptType, type);
        expect(receipts[row.id]!.rcptSign, 'COPY-SIGN');
        expect(receipts[row.id]!.rcptNo, 7);

        // It prints its own signature, and its PDF is stored under its row.
        expect(printer.printedSignatures, ['COPY-SIGN']);
        expect(printer.storedUnder, [row.id]);
      },
    );
  }

  test('a sale stores and prints its receipt under itself', () async {
    final result = await sign('NS');
    expect(addedRows, isEmpty);
    expect(result.presentationReceipt, isNull);
    expect(receipts['sale-1']!.rcptSign, 'COPY-SIGN');
    // Read back by the sale's id, and its PDF stored under the sale.
    expect(printer.printedSignatures, ['COPY-SIGN']);
    expect(printer.storedUnder, ['sale-1']);
  });

  test('an exchange return is stored under its own return row', () async {
    await sign('NR', from: _exchangeReturn());
    expect(addedRows, isEmpty, reason: 'the exchange writes its own row');
    expect(receipts['ret-1']!.rcptSign, 'COPY-SIGN');
    expect(receipts['sale-1']!.rcptSign, 'SALE-SIGN');
    expect(printer.storedUnder, ['ret-1']);
  });

  test(
    'a copy stored without a reply still prints its own signature',
    () async {
      createReturnsNull = true;
      await sign('CS');
      expect(receipts['sale-1']!.rcptSign, 'SALE-SIGN');
      expect(printer.printedSignatures, ['COPY-SIGN']);
      expect(printer.storedUnder, [addedRows.single.id]);
    },
  );

  test('a copy whose receipt fails to save after its row is written '
      'is reported signed, with its own receipt', () async {
    createFailure = Exception('db locked');
    await expectLater(
      sign('CS'),
      throwsA(
        isA<ReceiptSignedNotPrintedException>().having(
          (e) => e.receipt?.transactionId,
          'receipt row',
          // The copy's own row, so Print again stores the PDF there too.
          predicate<String?>((id) => id != null && id != 'sale-1'),
        ),
      ),
    );
    expect(addedRows, hasLength(1), reason: 'one row, nothing half-done twice');
    expect(tax.calls, 1);
    expect(receipts['sale-1']!.rcptSign, 'SALE-SIGN');
    expect(printer.printedSignatures, isEmpty);
  });

  test('signOnly refuses a copy before asking RRA', () async {
    await expectLater(sign('CS', signOnly: true), throwsArgumentError);
    expect(tax.calls, 0);
    expect(addedRows, isEmpty);
  });

  test('signOnly still signs a sale', () async {
    final result = await sign('NS', signOnly: true);
    expect(result.response.resultCd, '000');
    expect(result.deferredPersist, isNotNull);
    expect(tax.calls, 1);
  });

  test('a copy printed again without its receipt fails, never prints the '
      "sale's", () async {
    await expectLater(
      TaxController<ITransaction>(
        object: _sale(),
        printer: printer,
      ).handleReceipt(
        filterType: FilterType.CS,
        presentationOnly: true,
        signedResponse: _signed(),
        transactionItems: [_line],
        skipPresentation: true,
      ),
      throwsException,
    );
    expect(printer.printedSignatures, isEmpty);
  });
}
