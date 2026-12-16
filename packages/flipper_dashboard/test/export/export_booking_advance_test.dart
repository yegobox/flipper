import 'package:flipper_dashboard/export/export_report_transactions.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/export/export_booking_advance_test.dart

ITransaction _tx(
  String id,
  String? type,
  String receipt, {
  double subTotal = 1000,
  String? categoryId,
  String status = 'completed',
  bool? isLoan,
  double? refundedAmount,
}) => ITransaction(
  id: id,
  agentId: 'a',
  branchId: 'b',
  status: status,
  isLoan: isLoan,
  transactionType: type,
  receiptType: receipt,
  paymentType: 'Cash',
  cashReceived: 0,
  customerChangeDue: 0,
  updatedAt: DateTime(2026),
  isIncome: receipt == 'Cash In',
  isExpense: receipt == 'Cash Out',
  subTotal: subTotal,
  categoryId: categoryId,
  refundedAmount: refundedAmount,
);

void main() {
  test('the Cash In sheet leaves hotel booking advances out', () {
    final rows = exportCashInTransactionsOnly([
      _tx('owner', 'Owner deposit', 'Cash In'),
      _tx('advance', 'Booking advance', 'Cash In'),
      _tx('sale', 'Sale', 'NS'),
      // The owner's own category of that name is ordinary money in.
      _tx('mine', 'Booking advance', 'Cash In', categoryId: 'cat-1'),
    ]);
    expect(rows.map((t) => t.id), ['owner', 'mine']);
  });

  test('the expense sheet leaves applied and refunded advances out', () {
    final rows = exportExpenseTransactionsOnly([
      _tx('rent', 'Rent', 'Cash Out'),
      _tx('applied', 'Booking advance applied', 'Cash Out'),
      _tx('refunded', 'Booking advance refunded', 'Cash Out'),
    ]);
    expect(rows.map((t) => t.id), ['rent']);
  });

  test('the summary footer keeps advance rows out of its total', () {
    final rows = [
      _tx('sale', 'Sale', 'NS', subTotal: 100000),
      _tx('advance', 'Booking advance', 'Cash In', subTotal: 30000),
      _tx('applied', 'Booking advance applied', 'Cash Out', subTotal: 30000),
      _tx('rent', 'Rent', 'Cash Out', subTotal: 5000),
      _tx('owner', 'Owner deposit', 'Cash In', subTotal: 2000),
    ];
    // Sale + Cash In − expense, as before; the advances add nothing.
    expect(reportSummaryFooterTotal(rows), 97000);
    // A page holding only an advance totals zero, as the Total Sales card.
    expect(reportSummaryFooterTotal([rows[1]]), 0);
  });

  test('the summary footer lists open tickets but does not total them', () {
    final rows = [
      _tx('sale', 'Sale', 'NS', subTotal: 10000),
      _tx('ticket', 'Sale', 'NS', subTotal: 250000, status: 'parked'),
      _tx(
        'credit',
        'Sale',
        'NS',
        subTotal: 4000,
        status: 'parked',
        isLoan: true,
      ),
    ];
    // The open ticket is not sold yet; a parked credit sale is.
    expect(reportSummaryFooterTotal(rows), 14000);
  });

  test('the summary footer does not count copies, and refunds go back', () {
    final rows = [
      _tx('sale', 'Sale', 'NS', subTotal: 64000),
      for (var i = 0; i < 6; i++) _tx('copy$i', 'CS', 'CS', subTotal: 64000),
      _tx('training', 'Sale', 'TS', subTotal: 5000),
      _tx('proforma', 'Sale', 'PS', subTotal: 7000),
      // A refund marks its sale refunded; with EBM it also signs an NR.
      _tx(
        'refunded',
        'Sale',
        'NS',
        subTotal: 80000,
        status: 'refunded',
        refundedAmount: 80000,
      ),
      _tx('refund', 'NR', 'NR', subTotal: 80000),
      // Without EBM a partial refund leaves only the sale, partly refunded.
      _tx(
        'partly',
        'Sale',
        'NS',
        subTotal: 50000,
        status: 'partially_refunded',
        refundedAmount: 20000,
      ),
    ];
    // 64,000 + the 30,000 kept; the refunded 80,000 sale nets to nothing,
    // once (its NR does not take it off again).
    expect(reportSummaryFooterTotal(rows), 94000);
  });
}
