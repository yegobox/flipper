import 'package:flipper_dashboard/data_view_reports/DynamicDataSource.dart';
import 'package:flipper_dashboard/export/export_report_transactions.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/export/report_export_lines_test.dart

ITransaction _tx(
  String id,
  String receipt, {
  double? taxAmount,
  String? exchangeId,
}) => ITransaction(
  id: id,
  agentId: 'a',
  branchId: 'b',
  status: 'completed',
  transactionType: 'Sale',
  receiptType: receipt,
  paymentType: 'Cash',
  cashReceived: 0,
  customerChangeDue: 0,
  updatedAt: DateTime(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  subTotal: 45500,
  taxAmount: taxAmount,
  exchangeId: exchangeId,
);

TransactionItem _line(String id, String transactionId) => TransactionItem(
  id: id,
  name: id,
  transactionId: transactionId,
  branchId: 'b',
  variantId: 'v-$id',
  qty: 1,
  price: 1000,
  prc: 1000,
  discount: 0,
  ttCatCd: null,
);

void main() {
  group('countedSalesExportLines', () {
    test('a day of only training sales exports no lines', () async {
      var asked = false;
      final lines = await countedSalesExportLines(
        [_tx('training', 'TS')],
        loadLines: (counted) async {
          asked = true;
          return [_line('t1', 'training')];
        },
        fallback: (counted) async {
          asked = true;
          return [_line('t1', 'training')];
        },
      );
      expect(lines, isEmpty);
      expect(asked, isFalse, reason: 'nothing counts, so nothing is loaded');
    });

    test('only counted sales give lines', () async {
      List<ITransaction>? loadedFor;
      final lines = await countedSalesExportLines(
        [_tx('sale', 'NS'), _tx('training', 'TS'), _tx('copy', 'CS')],
        loadLines: (counted) async {
          loadedFor = counted;
          // A loader that returns more than asked is still trimmed.
          return [_line('s1', 'sale'), _line('t1', 'training')];
        },
      );
      expect(loadedFor!.map((t) => t.id), ['sale']);
      expect(lines.map((l) => l.id), ['s1']);
    });

    test('the fallback reloads counted sales only', () async {
      List<ITransaction>? fellBackFor;
      final lines = await countedSalesExportLines(
        [_tx('sale', 'NS'), _tx('training', 'TS')],
        loadLines: (counted) async => [],
        fallback: (counted) async {
          fellBackFor = counted;
          return [_line('s1', 'sale'), _line('t1', 'training')];
        },
      );
      expect(fellBackFor!.map((t) => t.id), ['sale']);
      expect(lines.map((l) => l.id), ['s1']);
    });
  });

  test('an export with no lines is a warning, not a failure', () {
    expect(isNoLineItemsToExport(StateError(noLineItemsToExport)), isTrue);
    expect(isNoLineItemsToExport(StateError('export_failed')), isFalse);
    expect(isNoLineItemsToExport(Exception(noLineItemsToExport)), isFalse);
  });

  group('Tax column', () {
    test('a refund shows its VAT negative, like its sale total', () {
      expect(
        TransactionSummaryTax.taxColumn(_tx('r', 'NR', taxAmount: 6101.69)),
        -6101.69,
      );
    });

    test('an exchange return shows its VAT negative', () {
      expect(
        TransactionSummaryTax.taxColumn(
          _tx('x', 'NR', taxAmount: 500, exchangeId: 'ex1'),
        ),
        -500,
      );
    });

    test('a sale and a copy keep their VAT positive', () {
      expect(
        TransactionSummaryTax.taxColumn(_tx('s', 'NS', taxAmount: 6406.78)),
        6406.78,
      );
      expect(
        TransactionSummaryTax.taxColumn(_tx('c', 'CS', taxAmount: 4881.36)),
        4881.36,
      );
    });
  });
}
