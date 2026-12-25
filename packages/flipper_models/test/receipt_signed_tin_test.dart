import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_models/helpers/rra_signing_watch.dart';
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

// flutter test test/receipt_signed_tin_test.dart

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// RRA: records the buyer TIN on the sale at the moment it is signed.
class _FakeTax extends Mock implements TaxApi {
  final signedTins = <String?>[];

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
    signedTins.add(transaction.customerTin);
    return RwApiResponse(
      resultCd: '000',
      resultMsg: 'ok',
      usedInvcNo: 7,
      data: Data(
        rcptNo: 7,
        totRcptNo: 7,
        intrlData: 'INTRL',
        rcptSign: 'SIGN',
        sdcId: 'SDC',
        mrcNo: 'MRC',
        vsdcRcptPbctDate: '20261210120000',
      ),
    );
  }
}

/// The receipt printer: records the buyer TIN each receipt prints.
class _FakePrint implements Print {
  final printedTins = <String?>[];
  final fiscal = <bool>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #print) {
      final args = invocation.namedArguments;
      printedTins.add(args[#customerTin] as String?);
      fiscal.add(args[#isFiscalReceipt] as bool? ?? true);
      (args[#printCallback] as Function(Uint8List))(Uint8List.fromList([1]));
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

ITransaction _sale({String? customerTin, String? branchId = 'b1'}) =>
    ITransaction(
      id: 'sale-1',
      branchId: branchId,
      agentId: 'a1',
      status: COMPLETE,
      transactionType: 'Sale',
      paymentType: 'CASH',
      subTotal: 1000,
      cashReceived: 1000,
      customerChangeDue: 0,
      customerId: 'c1',
      customerName: 'Buyer',
      customerTin: customerTin,
      updatedAt: DateTime.now(),
      isIncome: true,
      isExpense: false,
    );

ITransaction _stored({String? customerTin}) => _sale(customerTin: customerTin);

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

/// A fiscal receipt prints exactly the buyer TIN RRA signed: a stale
/// in-memory sale takes its stored TIN *before* signing, and printing never
/// fills in a TIN the signed request did not carry.
void main() {
  late _MockCapella capella;
  late _MockBox box;
  late _FakeTax tax;
  late _FakePrint printer;

  void storedSale(Future<ITransaction?> Function() answer) => when(
    () => capella.getTransaction(branchId: 'b1', id: 'sale-1'),
  ).thenAnswer((_) => answer());

  setUp(() async {
    await getIt.reset();
    capella = _MockCapella();
    box = _MockBox();
    tax = _FakeTax();
    printer = _FakePrint();
    final strategy = _MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    getIt.registerSingleton<TaxApi>(tax);
    when(() => strategy.current).thenReturn(capella);
    when(() => strategy.getStrategy(any())).thenReturn(capella);

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.getUserLoggingEnabled()).thenReturn(false);
    // A TIN cached on this device for some other sale: never printed on a
    // fiscal receipt it was not signed into.
    when(() => box.customerTin()).thenReturn('999999999');
    // The attached customer's record has a TIN too.
    when(() => capella.customers(id: 'c1')).thenAnswer(
      (_) => [Customer(id: 'c1', custNm: 'Buyer', custTin: '888888888')],
    );

    when(
      () => capella.getCounters(branchId: 'b1', fetchRemote: false),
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
          receiptType: 'NS',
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
    for (final type in ['A', 'B', 'C', 'D', 'TT']) {
      when(
        () => capella.getByTaxType(taxtype: type),
      ).thenAnswer((_) => Configurations(taxType: type, taxPercentage: 18));
    }
    when(
      () => capella.getPaymentType(transactionId: 'sale-1'),
    ).thenAnswer((_) => <TransactionPaymentRecord>[]);
    when(
      () => capella.updateTransaction(
        transactionId: 'sale-1',
        receiptPrinted: true,
      ),
    ).thenAnswer((_) async {});
  });

  tearDown(() async => getIt.reset());

  void attachedCustomer(FutureOr<List<Customer>> Function() answer) =>
      when(() => capella.customers(id: 'c1')).thenAnswer((_) => answer());

  /// Signs [sale] and prints its receipt the way a quick sale does: sign
  /// first, then present from the signed response with the same sale object.
  Future<void> signThenPrint(ITransaction sale) async {
    final controller = TaxController<ITransaction>(
      object: sale,
      printer: printer,
    );
    final signed = await controller.printReceipt(
      receiptType: 'TS',
      transaction: sale,
      salesSttsCd: '02',
      customerName: 'Buyer',
      transactionItems: [_line],
      persistReceiptTransactionFields: false,
      signOnly: true,
    );
    await controller.printReceipt(
      receiptType: 'TS',
      transaction: sale,
      salesSttsCd: '02',
      customerName: 'Buyer',
      transactionItems: [_line],
      persistReceiptTransactionFields: false,
      presentationOnly: true,
      signedResponse: signed.response,
      presentationReceiptForPdf: signed.presentationReceipt,
      skipPresentation: true,
    );
  }

  group('fiscal receipt', () {
    test(
      'stale sale with a stored TIN: RRA signs it and the receipt prints it',
      () async {
        storedSale(() async => _stored(customerTin: '123456789'));
        final sale = _sale();

        await signThenPrint(sale);

        expect(tax.signedTins, ['123456789']);
        expect(printer.printedTins, ['123456789']);
        expect(sale.customerTin, '123456789');
      },
    );

    test('sale signed with no TIN (LoanCustomerLinker) prints none', () async {
      // Linked after signing with includeTin: false: the stored sale has the
      // customer but no TIN.
      storedSale(() async => _stored());
      final sale = _sale();

      await signThenPrint(sale);

      expect(tax.signedTins, [null]);
      expect(printer.printedTins, [null]);
    });

    test(
      'a training sale signed with no TIN never prints the customer TIN',
      () async {
        // The attached customer has a TIN, but neither copy of the sale does:
        // RRA signed a TS without one, so the receipt prints none.
        storedSale(() async => _stored());
        final sale = _sale();

        await signThenPrint(sale);

        expect(tax.signedTins, [null]);
        expect(printer.printedTins, [null]);
        verifyNever(() => capella.customers(id: any(named: 'id')));
      },
    );

    test('printing never fills a blank signed TIN', () async {
      var reads = 0;
      // The stored sale gains a TIN only after this sale was signed.
      storedSale(() async => _stored(customerTin: reads++ == 0 ? null : 'T'));
      final sale = _sale();

      await signThenPrint(sale);

      expect(tax.signedTins, [null]);
      expect(printer.printedTins, [null]);
      expect(reads, 1, reason: 'the print path reads nothing');
    });

    test('an in-memory TIN is signed as is, with no read', () async {
      final sale = _sale(customerTin: '111111111');

      await signThenPrint(sale);

      expect(tax.signedTins, ['111111111']);
      expect(printer.printedTins, ['111111111']);
      verifyNever(
        () => capella.getTransaction(
          branchId: any(named: 'branchId'),
          id: any(named: 'id'),
        ),
      );
    });

    test('a failed read signs and prints the sale as it was', () async {
      storedSale(() async => throw Exception('ditto busy'));
      final sale = _sale();

      await signThenPrint(sale);

      expect(tax.signedTins, [null]);
      expect(printer.printedTins, [null]);
    });
  });

  group('storedSaleCustomerTin', () {
    test('gives up after two seconds', () async {
      storedSale(() => Completer<ITransaction?>().future);
      final clock = Stopwatch()..start();

      expect(await storedSaleCustomerTin(_sale()), isNull);
      expect(clock.elapsed, greaterThanOrEqualTo(const Duration(seconds: 2)));
      expect(clock.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('a sale with no branch reads nothing', () async {
      expect(await storedSaleCustomerTin(_sale(branchId: null)), isNull);
      expect(await storedSaleCustomerTin(_sale(branchId: '')), isNull);
      verifyNever(
        () => capella.getTransaction(
          branchId: any(named: 'branchId'),
          id: any(named: 'id'),
        ),
      );
    });

    test('a blank stored TIN is no TIN', () async {
      storedSale(() async => _stored(customerTin: '  '));
      expect(await storedSaleCustomerTin(_sale()), isNull);
    });
  });

  group('signedReceiptCustomerTin', () {
    test('prints the signed TIN, never the cached one', () {
      expect(signedReceiptCustomerTin(_sale(customerTin: '1')), '1');
      expect(signedReceiptCustomerTin(_sale(customerTin: ' ')), isNull);
      expect(signedReceiptCustomerTin(_sale()), isNull);
    });
  });

  group('non-fiscal receipt', () {
    Future<void> printNonFiscal(ITransaction sale) =>
        TaxController<ITransaction>(
          object: sale,
          printer: printer,
        ).buildNonFiscalReceiptPdfBytes(
          transaction: sale,
          transactionItems: [_line],
        );

    test('keeps the stored-sale fallback', () async {
      storedSale(() async => _stored(customerTin: '123456789'));

      await printNonFiscal(_sale());

      expect(printer.printedTins, ['123456789']);
      expect(printer.fiscal, [false]);
    });

    test('in-memory TIN first, with no read', () async {
      await printNonFiscal(_sale(customerTin: '111111111'));

      expect(printer.printedTins, ['111111111']);
      verifyNever(
        () => capella.getTransaction(
          branchId: any(named: 'branchId'),
          id: any(named: 'id'),
        ),
      );
    });

    test('then the attached customer\'s TIN', () async {
      storedSale(() async => _stored());

      await printNonFiscal(_sale());

      expect(printer.printedTins, ['888888888']);
    });

    test('failed reads fall back to the cached TIN', () async {
      storedSale(() async => throw Exception('ditto busy'));
      attachedCustomer(() async => throw Exception('ditto busy'));

      await printNonFiscal(_sale());

      expect(printer.printedTins, ['999999999']);
    });

    test('no TIN anywhere prints none', () async {
      storedSale(() async => _stored());
      attachedCustomer(() => <Customer>[]);
      when(() => box.customerTin()).thenReturn(' ');

      await printNonFiscal(_sale());

      expect(printer.printedTins, [null]);
    });
  });
}
