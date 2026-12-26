import 'dart:convert';
import 'dart:typed_data';

import 'package:flipper_dashboard/features/hotel_mode/hotel_folio_pdf.dart';
import 'package:flipper_dashboard/features/hotel_mode/hotel_quotation_pdf.dart';
import 'package:flipper_dashboard/features/tickets/utils/order_form_pdf.dart';
import 'package:flipper_dashboard/services/sale_receipt_pdf.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/models/hotel_quotation.dart';
import 'package:flipper_models/models/hotel_stay.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/pdf_emoji.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:receipt/OmniPrinterA4.dart';
import 'package:receipt/omni_printer.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/receipt_emoji_test.dart
//
// A name with an emoji printed an empty crossed box: the receipt font has no
// emojis. All names here are made up.

class _MockBox extends Mock implements LocalStorage {}

class _MockSync extends Mock implements DatabaseSyncInterface {}

class _MockStrategy extends Mock implements SyncStrategy {}

/// Neither saves nor opens the receipt.
mixin _KeepsNothing {
  Future<void> handlePdfData({
    required Uint8List pdfData,
    required List<String>? emails,
    bool? autoPrint = false,
    bool skipPresentation = false,
    bool deferPresentation = false,
    required String transactionId,
    required Uint8List image,
    String? customerName,
  }) async {}
}

class _Roll extends OmniPrinter with _KeepsNothing {}

class _A4 extends OmniPrinterA4 with _KeepsNothing {}

final _day = DateTime.utc(2026, 12, 26, 9);

ITransaction _sale({String? customerName}) => ITransaction(
  id: 'tx-emoji',
  branchId: 'branch-1',
  agentId: 'agent-1',
  reference: '7',
  status: 'complete',
  transactionType: 'Sale',
  subTotal: 1000,
  paymentType: 'CASH',
  cashReceived: 1000,
  customerChangeDue: 0,
  createdAt: _day,
  updatedAt: _day,
  isIncome: true,
  isExpense: false,
  customerName: customerName,
);

TransactionItem _item(String name) => TransactionItem(
  id: 'item-1',
  name: name,
  transactionId: 'tx-emoji',
  variantId: 'v1',
  qty: 1,
  price: 1000,
  prc: 1000,
  discount: 0,
  branchId: 'branch-1',
  ttCatCd: 'A',
  taxTyCd: 'A',
);

typedef _Build =
    Future<Uint8List> Function({
      String customer,
      String shop,
      String item,
      String type,
    });

Future<Uint8List> _receipt(
  dynamic printer, {
  String customer = 'Aline',
  String shop = 'Test Shop',
  String item = 'Bread',
  String type = 'NS',
}) async {
  late Uint8List pdf;
  await printer.generatePdfAndPrint(
    brandName: shop,
    brandAddress: 'Kigali',
    customerName: customer,
    customerPhone: '0780000000',
    items: [_item(item)],
    receiptType: type,
    originalInvoiceNumber: 1,
    transaction: _sale(customerName: customer),
    transactionId: 'tx-emoji',
    totalDiscount: 0.0,
    totalTax: '0',
    taxA: 0.0,
    taxB: 0.0,
    taxC: 0.0,
    taxD: 0.0,
    taxTT: 0.0,
    totalTaxA: 0.0,
    totalTaxB: 0.0,
    totalTaxC: 0.0,
    totalTaxD: 0.0,
    totalTaxTT: 0.0,
    cash: 1000.0,
    received: 1000.0,
    totalPayable: 1000.0,
    cashierName: 'Test',
    payMode: 'CASH',
    sdcId: 'SDC1',
    internalData: 'INTERNAL',
    receiptSignature: 'SIGN',
    receiptQrCode: 'QR',
    invoiceNum: 7,
    mrc: 'MRC1',
    rcptNo: 7,
    totRcptNo: 7,
    whenCreated: _day,
    timeFromServer: _day,
    vatEnabled: false,
    printCallback: (Uint8List bytes) => pdf = bytes,
  );
  return pdf;
}

/// How many pictures the PDF holds. A transparent one counts twice: the
/// picture and its mask.
int _images(Uint8List pdf) =>
    RegExp(r'/Subtype\s*/Image').allMatches(latin1.decode(pdf)).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final drawn = <String>[];

  setUpAll(() {
    final box = _MockBox();
    when(() => box.vatEnabled()).thenReturn(false);
    when(() => box.pmtTyCd()).thenReturn('01');
    when(() => box.mrc()).thenReturn('MRC1');
    getIt.allowReassignment = true;
    when(() => box.getBusinessId()).thenReturn(null);
    when(() => box.getBranchId()).thenReturn('branch-1');
    when(() => box.defaultCurrency()).thenReturn('RWF');
    when(() => box.A4()).thenReturn(false);
    getIt.registerSingleton<LocalStorage>(box);
    final sync = _MockSync();
    when(
      () => sync.getTotalPaidForTransaction(
        transactionId: any(named: 'transactionId'),
        branchId: any(named: 'branchId'),
      ),
    ).thenAnswer((_) async => 0);
    final strategy = _MockStrategy();
    when(() => strategy.current).thenReturn(sync);
    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(sync);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
  });

  setUp(() {
    drawn.clear();
    PdfEmoji.debugReset();
    PdfEmoji.draw = (emoji) {
      drawn.add(emoji);
      return PdfEmoji.drawEmoji(emoji);
    };
  });
  tearDown(PdfEmoji.debugReset);

  final papers = <String, _Build>{
    'roll':
        ({
          customer = 'Aline',
          shop = 'Test Shop',
          item = 'Bread',
          type = 'NS',
        }) => _receipt(
          _Roll(),
          customer: customer,
          shop: shop,
          item: item,
          type: type,
        ),
    'A4':
        ({
          customer = 'Aline',
          shop = 'Test Shop',
          item = 'Bread',
          type = 'NS',
        }) => _receipt(
          _A4(),
          customer: customer,
          shop: shop,
          item: item,
          type: type,
        ),
  };

  for (final MapEntry(key: paper, value: build) in papers.entries) {
    group('$paper receipt', () {
      test('shows each emoji of a name as one picture', () async {
        final plain = _images(await build());
        for (final name in [
          'Aline 🦋',
          '🦋',
          'Aline 🇷🇼',
          'Aline 👨‍👩‍👧',
          'Aline 👍🏽',
        ]) {
          expect(_images(await build(customer: name)), plain + 2, reason: name);
        }
        final many = await build(customer: 'Aline 🦋 ❤️ ☕');
        expect(_images(many), plain + 6);
      });

      test('shows them in the shop and product names', () async {
        final plain = _images(await build());
        expect(_images(await build(shop: 'Shop 🦋')), plain + 2);
        expect(_images(await build(item: 'Tea ☕')), plain + 2);
      });

      test('shows them on a refund, a copy and a training receipt', () async {
        for (final type in ['NR', 'CS', 'CR', 'TS', 'TR', 'PS']) {
          final plain = _images(await build(type: type));
          final emoji = await build(type: type, customer: 'Aline 🦋');
          expect(_images(emoji), plain + 2, reason: type);
        }
      });

      test('draws nothing for names without one', () async {
        await build(customer: 'Hélène', shop: 'Brand© Café');
        expect(drawn, isEmpty);
      });

      test('draws the same one only once over several receipts', () async {
        await build(customer: 'Aline 🦋');
        await build(customer: 'Beza 🦋', item: 'Tea 🦋');
        expect(drawn, ['🦋']);
      });

      test('still comes out when the drawing fails', () async {
        final plain = _images(await build());
        PdfEmoji.draw = (_) async => throw StateError('no font');
        expect(_images(await build(customer: 'Aline 🦋')), plain);
      });
    });
  }

  test('sale copy shows them in customer, shop and product names', () async {
    Future<int> images(String emoji) async => _images(
      await SaleReceiptPdf.build(
        transaction: _sale(customerName: 'Aline$emoji'),
        items: [_item('Tea$emoji')],
        currency: 'RWF',
        issuer: SaleReceiptIssuer(businessName: 'Shop$emoji'),
      ),
    );
    final plain = await images('');
    expect(await images(' 🦋'), plain + 2);
    expect(drawn, ['🦋']);
  });

  test('order form shows them in customer and product names', () async {
    Future<int> images({String customer = '', String item = ''}) async =>
        _images(
          await buildOrderFormPdfBytes(
            ticket: _sale(customerName: 'Aline$customer'),
            items: [_item('Tea$item')],
          ),
        );
    final plain = await images();
    expect(await images(customer: ' 🦋'), plain + 2);
    expect(await images(item: ' ☕'), plain + 2);
  });

  test('ticket bill shows them in names and note', () async {
    Future<int> images({
      String customer = '',
      String item = '',
      String note = '',
    }) async => _images(
      await renderTicketBillPdf(
        TicketBillData(
          businessName: 'Test Shop',
          reference: '7',
          customer: TicketPrintCustomer(name: 'Aline$customer'),
          lines: [
            TicketBillLine(
              name: 'Tea$item',
              qty: 1,
              unitPrice: 1000,
              lineTotal: 1000,
            ),
          ],
          note: 'Hot$note',
          total: 1000,
          paid: 0,
          currency: 'RWF',
        ),
      ),
    );
    final plain = await images();
    expect(await images(customer: ' 🦋'), plain + 2);
    expect(await images(item: ' ☕'), plain + 2);
    expect(await images(note: ' 🔥'), plain + 2);
  });

  test('hotel folio and quotation show them', () async {
    Future<int> folio(String emoji) async => _images(
      await HotelFolioPdf.build(
        stay: HotelStay(
          id: 's1',
          branchId: 'branch-1',
          transactionId: 'tx-emoji',
          nightlyRate: 1000,
          roomId: 'r1',
          roomName: '101',
          guestName: 'Aline$emoji',
          checkInAt: _day,
          expectedCheckOutAt: _day.add(const Duration(days: 1)),
        ),
        lines: [_item('Room')],
        folio: null,
        currency: 'RWF',
      ),
    );
    Future<int> quotation(String emoji) async => _images(
      await HotelQuotationPdf.build(
        quotation: HotelQuotation(
          id: 'q1',
          branchId: 'branch-1',
          reference: 'Q-1',
          roomType: 'Double',
          nightlyRate: 1000,
          roomId: 'r1',
          roomName: '101',
          guestName: 'Aline$emoji',
          checkInAt: _day,
          checkOutAt: _day.add(const Duration(days: 1)),
        ),
        currency: 'RWF',
      ),
    );
    expect(await folio(' 🦋'), await folio('') + 2);
    expect(await quotation(' 🦋'), await quotation('') + 2);
  });
}
