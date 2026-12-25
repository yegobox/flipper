import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flipper_services/delegation_receiver.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:receipt/print.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/repository/sent_job_zone.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/delegated_receipt_test.dart
//
// A computer signing another till's receipt used to overwrite the sale with
// its own copy: a refund turned the sale into a completed "NR", and named this
// computer's latest invoice to RRA as the one being refunded.

class _MockCapella extends Mock implements DatabaseSyncInterface {
  /// Not on the interface: the receiver reaches it on Capella itself.
  List<TransactionItem> transactionItemsFromDelegationSnapshots(
    List<dynamic> snapshots,
  ) => [
    for (final s in snapshots)
      if (s is Map) _line.copyWith(name: s['name'] as String),
  ];
}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// RRA: signs every receipt as number 7, signature COPY-SIGN.
class _FakeTax extends Mock implements TaxApi {
  int calls = 0;
  int? originalInvoice;
  String? branchWhileSigning;
  String? mobile;
  String? refundReason;
  String? tender;
  List<String> lines = [];
  String resultCd = '000';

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
    await watch?.beforeSend();
    calls++;
    originalInvoice = originalInvoiceNumber;
    mobile = custMblNo;
    refundReason = TillFallbacks.current.refundReason;
    tender = TillFallbacks.current.paymentTypeCode;
    lines = [for (final i in preloadedItems ?? <TransactionItem>[]) i.name];
    if (resultCd != '000') {
      return RwApiResponse(resultCd: resultCd, resultMsg: 'Invalid TIN');
    }
    branchWhileSigning = SentJobZone.current?.branchId;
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

  Future<void> addLine({required TransactionItem item}) =>
      capella.addTransactionItem(
        transaction: any(named: 'transaction'),
        item: item,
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
      );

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

  late _Store store;
  late List<Uint8List> paper;
  late List<List<String>> testPages;
  Object? printerError;

  setUp(() {
    store = _Store();
    paper = [];
    testPages = [];
    printerError = null;
    registerFallbackValue(_line);
    when(() => addLine(item: any(named: 'item'))).thenAnswer((_) async {});
    when(
      () => capella.transactions(id: any(named: 'id')),
    ).thenAnswer((_) async => [_sale()]);
    when(
      () => capella.getVariant(id: any(named: 'id')),
    ).thenAnswer((_) async => null);
    when(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        status: any(named: 'status'),
        requireCurrentStatus: any(named: 'requireCurrentStatus'),
      ),
    ).thenAnswer((_) async {});
    // This computer is serving someone else.
    when(() => box.customerName()).thenReturn('Somebody Else');
    when(() => box.getRefundReason()).thenReturn('99');
    when(() => box.pmtTyCd()).thenReturn('99');
  });

  TaxControllerReceiptWork work() => TaxControllerReceiptWork(
    capella: capella,
    store: store,
    printUnattended: (pdf) async {
      if (printerError != null) throw printerError!;
      paper.add(pdf);
    },
    printTestPage: (lines) async => testPages.add(lines),
    controllerFor: (tx) =>
        TaxController<ITransaction>(object: tx, printer: printer),
  );

  DelegationJob job(
    String type, {
    Map<String, dynamic> data = const {},
    Map<String, dynamic> doc = const {},
  }) => DelegationJob({
    '_id': 'sale-1',
    'transactionId': 'sale-1',
    'branchId': 'b1',
    'receiptType': type,
    'delegatedAt': '2026-12-25T08:00:00',
    'customerName': 'Buyer',
    'subTotal': 1000,
    'paymentType': 'MTN MOMO',
    'delegatedFromDevice': 'Till 2',
    'updatedAt': '2026-12-25T08:00:00',
    'additionalData': {
      'salesSttsCd': type.endsWith('R') ? '05' : '02',
      'originalInvoiceNumber': 5,
      'itemSnapshots': [
        {'name': 'Soap'},
      ],
      'transactionSnapshot': {
        'customerPhone': '+250 780 000 000',
        'sarTyCd': '11',
        'taxAmount': 152,
      },
      'till': {'refundReason': '06', 'paymentTypeCode': '06'},
      'senderCompletesSale': true,
      ...data,
    },
    ...doc,
  });

  Future<(List<int?>, Receipt?)> sign(DelegationJob job) async {
    final told = <int?>[];
    final receipt = await work().sign(
      job,
      watch: RraSigningWatch(
        beforeSend: () async => told.add(null),
        onSigned: (r) async => told.add(r.usedInvcNo),
      ),
    );
    return (told, receipt);
  }

  test('a refund names the sale\'s own invoice, with the sender\'s reason, '
      'and leaves the sale alone', () async {
    final refund = job('NR');
    final (told, receipt) = await sign(refund);

    expect(told, [null, 7]);
    expect(tax.branchWhileSigning, 'b1');
    expect(tax.originalInvoice, 5);
    expect(tax.refundReason, '06');
    expect(tax.tender, '06');
    expect(tax.mobile, '250780000000');
    expect(tax.lines, ['Soap']);
    // Its own row, the same one however often it is saved.
    final row = TaxControllerReceiptWork.receiptRowId(refund);
    expect(addedRows.single.id, row);
    expect(receipt!.transactionId, row);
    expect(store.onSale, isEmpty);
    verifyNever(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        status: any(named: 'status'),
        requireCurrentStatus: any(named: 'requireCurrentStatus'),
      ),
    );
  });

  test('a sale gets only what RRA assigned', () async {
    await sign(job('NS'));
    expect(store.onSale.single.keys, [
      'receiptType',
      'sarNo',
      'receiptNumber',
      'totalReceiptNumber',
      'invoiceNumber',
      'isProformaMode',
      'isTrainingMode',
      'updatedAt',
    ]);
    expect(store.onSale.single['receiptNumber'], 7);
    expect(addedRows, isEmpty);
  });

  test('an older till\'s sale is completed here, only if still open', () async {
    await sign(job('NS', data: {'senderCompletesSale': null, 'till': null}));
    // Its tender comes from the name on the job.
    expect(tax.tender, '06');
    verify(
      () => capella.updateTransaction(
        transactionId: 'sale-1',
        status: COMPLETE,
        requireCurrentStatus: PENDING,
      ),
    ).called(1);
  });

  test('RRA refusing is a failure, and nothing is recorded', () async {
    tax.resultCd = '881';
    await expectLater(sign(job('NS')), throwsException);
    expect(store.onSale, isEmpty);
  });

  test('signed before a restart: saved once, and RRA is not asked', () async {
    final copy = job('CS');
    final row = TaxControllerReceiptWork.receiptRowId(copy);
    final lines = <TransactionItem>[];
    when(
      () => capella.transactionItems(transactionId: row),
    ).thenAnswer((_) async => lines);
    when(() => addLine(item: any(named: 'item'))).thenAnswer((inv) async {
      lines.add(inv.namedArguments[#item] as TransactionItem);
    });

    // The first try stopped after its lines and its row.
    createFailure = StateError('disk');
    await expectLater(
      work().saveSigned(copy, _signed()),
      throwsA(isA<ReceiptSignedNotPrintedException>()),
    );
    expect(lines, hasLength(1));

    // The next one adds only what is missing: the receipt itself.
    createFailure = null;
    final again = await work().saveSigned(copy, _signed());
    expect(again!.rcptSign, 'COPY-SIGN');
    expect(again.transactionId, row);
    expect(lines, hasLength(1));
    // Adding the row again replaces it.
    expect({for (final r in addedRows) r.id}, {row});
    expect(tax.calls, 0);
  });

  test('saved late: newer receipt numbers are not turned back', () async {
    when(
      () => capella.getCounters(
        branchId: 'b1',
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => [
        brick.Counter(
          branchId: 'b1',
          curRcptNo: 9,
          totRcptNo: 9,
          invcNo: 9,
          businessId: 'biz',
          createdAt: DateTime.now(),
          lastTouched: DateTime.now(),
          receiptType: 'NS',
          bhfId: '00',
        ),
      ],
    );
    await work().saveSigned(job('CS'), _signed());
    verifyNever(
      () => capella.updateCounters(
        counters: any(named: 'counters'),
        receiptSignature: any(named: 'receiptSignature'),
        consumedInvcNo: any(named: 'consumedInvcNo'),
      ),
    );
  });

  test('on paper but not noted on the sale: still printed', () async {
    store.saleError = StateError('store busy');
    await work().print(job('NS'), _signed());
    expect(paper, hasLength(1));
  });

  test('prints the signed receipt on paper and marks the sale', () async {
    await work().print(job('NS'), _signed());
    expect(paper, hasLength(1));
    expect(store.onSale.single, {'receiptPrinted': true});
    expect(tax.calls, 0);
  });

  test(
    'a copy whose receipt was never saved prints from RRA\'s reply',
    () async {
      final copy = job('CS', doc: {'signedAt': '2026-12-25T08:00:05Z'});
      await work().print(copy, _signed());
      expect(printer.printedSignatures, ['COPY-SIGN']);
      expect(printer.storedUnder, [
        TaxControllerReceiptWork.receiptRowId(copy),
      ]);
      expect(
        store.onSale,
        isEmpty,
        reason: 'the sale did not print, its copy did',
      );
    },
  );

  test('print only, signed by the sender: laid out from its own reply, and the '
      'sale is left alone', () async {
    final only = job('NS', doc: {'kind': 'print'});
    await work().print(only, _signed());
    expect(printer.printedSignatures, ['COPY-SIGN']);
    expect(paper, hasLength(1));
    expect(tax.calls, 0);
    expect(store.onSale, isEmpty);
    verifyNever(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        receiptPrinted: any(named: 'receiptPrinted'),
      ),
    );
  });

  test('print only, from a shop not on EBM: the plain receipt', () async {
    await work().print(job('NS', doc: {'kind': 'print'}), null);
    expect(paper, hasLength(1));
    expect(tax.calls, 0);
    expect(store.onSale, isEmpty);
    verifyNever(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        receiptPrinted: any(named: 'receiptPrinted'),
      ),
    );
  });

  test('a receipt sent away can be had as a PDF, printing nothing', () async {
    final sent = job(
      'NS',
      doc: {
        'kind': 'print',
        ...DelegationJob.freshStep('2026-12-25T08:00:00'),
        ...DelegationJob({
          'receiptType': 'NS',
        }).signedFields(_signed(), at: DateTime.utc(2026, 12, 25)),
      },
    );
    final pdf = await pdfOfSentReceipt(
      sent,
      capella: capella,
      store: store,
      controllerFor: (tx) =>
          TaxController<ITransaction>(object: tx, printer: printer),
    );
    expect(printer.printedSignatures, ['COPY-SIGN']);
    expect(pdf, isNotEmpty);
    expect(paper, isEmpty);
    expect(tax.calls, 0);
    expect(store.onSale, isEmpty);
    // Signed on the computer that could not print it: only looked at, so the
    // sale is not marked as printed.
    final signedHere = job(
      'NS',
      doc: {
        ...DelegationJob.freshStep('2026-12-25T08:00:00'),
        'step': 'printFailed',
        ...DelegationJob({
          'receiptType': 'NS',
        }).signedFields(_signed(), at: DateTime.utc(2026, 12, 25)),
      },
    );
    await pdfOfSentReceipt(
      signedHere,
      capella: capella,
      store: store,
      controllerFor: (tx) =>
          TaxController<ITransaction>(object: tx, printer: printer),
    );
    expect(printer.printedSignatures, hasLength(2));
    expect(tax.calls, 0);
    expect([...paper, ...store.onSale], isEmpty);
    // One that still has to be signed has nothing to show.
    await expectLater(
      pdfOfSentReceipt(job('NS'), capella: capella, store: store),
      throwsArgumentError,
    );
  });

  test(
    'print only shows what the sender saw, not an older copy here',
    () async {
      // Fresh from this computer's store: nothing received yet.
      final sent = await ITransactionDittoAdapter.instance.toDittoDocument(
        ITransaction(
          id: 'sale-1',
          branchId: 'b1',
          agentId: 'a1',
          status: 'completed',
          transactionType: 'Sale',
          paymentType: 'CASH',
          subTotal: 1000,
          cashReceived: 2000,
          customerChangeDue: 1000,
          isIncome: true,
          isExpense: false,
          updatedAt: DateTime.utc(2026, 12, 25),
        ),
      );
      ITransaction? shown;
      await pdfOfSentReceipt(
        job('NS', doc: {'kind': 'print'}, data: {'transactionSnapshot': sent}),
        capella: capella,
        store: store,
        controllerFor: (tx) =>
            TaxController<ITransaction>(object: shown = tx, printer: printer),
      );
      expect(shown!.cashReceived, 2000);
      verifyNever(() => capella.transactions(id: any(named: 'id')));
    },
  );

  test('a test print is a small page, not a receipt', () async {
    await work().print(
      job(
        'TEST',
        doc: {
          'kind': 'print',
          'test': true,
          'additionalData': {
            'page': ['TEST', 'Till 2'],
          },
        },
      ),
      null,
    );
    expect(testPages, [
      ['TEST', 'Till 2'],
    ]);
    expect(paper, isEmpty);
    expect(store.onSale, isEmpty);
  });

  test('no paper is a failure', () async {
    printerError = Exception('printer off');
    await expectLater(work().print(job('NS'), _signed()), throwsException);
    expect(store.onSale, isEmpty);
  });

  group('the sale has not synced in yet', () {
    setUp(
      () => when(
        () => capella.transactions(id: any(named: 'id')),
      ).thenAnswer((_) async => []),
    );

    test('it comes from the job', () async {
      final sale = _sale();
      final doc = await ITransactionDittoAdapter.instance.toDittoDocument(sale);
      final (told, _) = await sign(
        job('NS', data: {'transactionSnapshot': doc}),
      );
      expect(told, [null, 7]);
    });

    test('and the job has none: said, before RRA', () async {
      await expectLater(
        sign(job('NS', data: {'transactionSnapshot': null})),
        throwsException,
      );
      expect(tax.calls, 0);
    });
  });

  group('an older job without its lines', () {
    test('finds them by id, then by sale', () async {
      when(
        () => capella.transactionItems(itemIds: ['l1']),
      ).thenAnswer((_) async => [_line.copyWith(name: 'By id')]);
      final byId = {
        'itemSnapshots': null,
        'items': ['l1'],
      };
      await sign(job('NS', data: byId));
      expect(tax.lines, ['By id']);

      when(
        () => capella.transactionItems(itemIds: ['l1']),
      ).thenAnswer((_) async => []);
      when(
        () => capella.transactionItems(transactionId: 'sale-1'),
      ).thenAnswer((_) async => [_line.copyWith(name: 'By sale')]);
      await sign(job('NS', data: byId));
      expect(tax.lines, ['By sale']);
    });

    test('and nowhere else: said, before RRA', () async {
      await expectLater(
        sign(job('NS', data: {'itemSnapshots': null})),
        throwsException,
      );
      expect(tax.calls, 0);
    });
  });

  test(
    'wired up: tells the people here, prints, and mirrors the end',
    () async {
      final notified = <String>[];
      final mirrored = <String>[];
      store.job = job('NS', doc: {'status': 'delegated'}).doc;
      final fake = _FakeWork();
      final receiver = buildDelegationReceiver(
        box: box,
        capella: capella,
        store: store,
        notify: (job, step) async => notified.add(step.name),
        mirror: (d) async => mirrored.add(d.status),
        work: fake,
      );
      addTearDown(receiver.stop);
      receiver.enqueue([
        DelegationJob({...store.job!}),
      ]);
      await receiver.idle;
      expect(notified, ['printed']);
      expect(fake.printed, 1);
      expect(mirrored, ['completed']);

      // On another branch the job waits.
      when(() => box.getBranchId()).thenReturn('b2');
      store.job = job('NS', doc: {'status': 'delegated'}).doc;
      receiver.enqueue([
        DelegationJob({...store.job!}),
      ]);
      await receiver.idle;
      expect(fake.printed, 1);
    },
  );

  test('trouble is told once, and a test page only when it fails', () async {
    final notified = <String>[];
    final receiver = buildDelegationReceiver(
      box: box,
      capella: capella,
      store: store,
      notify: (job, step) async => notified.add('${job.id} ${step.name}'),
      mirror: (_) async {},
      work: _FakeWork(),
    );
    DelegationJob print(String id, {bool test = false}) => DelegationJob({
      '_id': id,
      'kind': DelegationJob.printKind,
      'test': test,
      'delegatedAt': 'now',
    });
    final done = receiver.onFinished!;
    await done(print('p1'), DelegationStep.printFailed);
    await done(print('p1'), DelegationStep.printFailed);
    await done(print('p1'), DelegationStep.printed);
    await done(print('t1', test: true), DelegationStep.printed);
    await done(print('t2', test: true), DelegationStep.printFailed);
    expect(notified, ['p1 printFailed', 'p1 printed', 't2 printFailed']);
  });

  test('its own printer and signer are used unless told otherwise', () {
    expect(
      buildDelegationReceiver(
        box: box,
        capella: capella,
        store: store,
        notify: (_, _) async {},
        mirror: (_) async {},
      ).work,
      isA<TaxControllerReceiptWork>(),
    );
  });
}

class _FakeWork implements DelegatedReceiptWork {
  int printed = 0;

  @override
  Future<Receipt?> sign(
    DelegationJob job, {
    required RraSigningWatch watch,
  }) async {
    await watch.beforeSend();
    await watch.onSigned(_signed());
    return null;
  }

  @override
  Future<Receipt?> saveSigned(DelegationJob job, RwApiResponse reply) async =>
      null;

  @override
  Future<void> print(
    DelegationJob job,
    RwApiResponse? reply, {
    Receipt? receipt,
  }) async => printed++;
}

/// Holds one job, and what was written on its sale.
class _Store implements DelegationJobStore {
  Map<String, dynamic>? job;
  Object? saleError;
  final onSale = <Map<String, dynamic>>[];

  @override
  Stream<List<DelegationJob>> watch({
    required String branchId,
    required String deviceId,
  }) => const Stream.empty();

  @override
  Future<DelegationJob?> read(String id) async =>
      job == null ? null : DelegationJob({...job!});

  @override
  Future<void> saveStep(
    DelegationJob job,
    DelegationStep step, {
    Map<String, dynamic> fields = const {},
  }) async => this.job!.addAll({
    'status': job.statusFor(step),
    'step': step.name,
    'stepFor': job.sentAt,
    ...fields,
  });

  @override
  Future<void> keepSigned(
    DelegationJob job,
    Map<String, dynamic> fields,
  ) async {}

  @override
  Future<void> sendToPrint(DelegationJob job) async {}

  @override
  Stream<DelegationJob?> watchJob(String id) => const Stream.empty();

  @override
  Future<void> recordOnSale({
    required String transactionId,
    required String branchId,
    required Map<String, dynamic> fields,
  }) async {
    if (saleError != null) throw saleError!;
    onSale.add(fields);
  }
}
