import 'dart:typed_data';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:receipt/print.dart';
import 'package:supabase_models/brick/models/all_models.dart' as brick;
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/receipt_copy_own_receipt_test.dart
//
// A copy (CS) is signed by RRA as a receipt of its own, saved as a new row.
// Its signature used to be stored under the sale's id, replacing the sale's
// own receipt (number, signature, QR) with the copy's.

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// RRA: signs every receipt as number 7, signature COPY-SIGN.
class _FakeTax extends Mock implements TaxApi {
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
  }) async => RwApiResponse(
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
}

/// The receipt printer: records the signature each receipt prints.
class _FakePrint implements Print {
  final printedSignatures = <String?>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #print) {
      final args = invocation.namedArguments;
      printedSignatures.add(args[#receiptSignature] as String?);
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

void main() {
  late _MockCapella capella;
  late _MockBox box;
  late _FakePrint printer;

  /// Stored receipts by transactionId, upserted like the real createReceipt.
  late Map<String, Receipt> receipts;
  late List<ITransaction> addedRows;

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
    addedRows = [];
    receipts = {
      'sale-1': Receipt(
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
      ),
    };
    final strategy = _MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    getIt.registerSingleton<TaxApi>(_FakeTax());
    when(() => strategy.current).thenReturn(capella);
    when(() => strategy.getStrategy(any())).thenReturn(capella);

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.getUserLoggingEnabled()).thenReturn(false);
    when(() => box.customerTin()).thenReturn(null);
    when(() => box.customerName()).thenReturn(null);
    when(() => box.currentSaleCustomerPhoneNumber()).thenReturn(null);
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(null);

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

  test('a copy keeps the sale receipt and prints its own signature', () async {
    final sale = _sale();
    await TaxController<ITransaction>(
      object: sale,
      printer: printer,
    ).printReceipt(
      receiptType: 'CS',
      transaction: sale,
      salesSttsCd: '02',
      customerName: 'Buyer',
      originalInvoiceNumber: 5,
      transactionItems: [_line],
      skipPresentation: true,
    );

    // The sale's own receipt is untouched.
    expect(receipts['sale-1']!.rcptSign, 'SALE-SIGN');
    expect(receipts['sale-1']!.rcptNo, 5);

    // The copy's signature is stored under the copy's own row.
    final copy = addedRows.single;
    expect(copy.receiptType, 'CS');
    expect(receipts[copy.id]!.rcptSign, 'COPY-SIGN');
    expect(receipts[copy.id]!.rcptNo, 7);

    // And the copy prints its own signature.
    expect(printer.printedSignatures, ['COPY-SIGN']);
  });
}
