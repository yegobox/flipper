import 'package:flipper_dashboard/export/export_report_transactions.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/export/export_report_totals_test.dart

ITransaction _tx(
  String id,
  String receipt, {
  double subTotal = 64000,
  String status = 'completed',
  bool? isLoan,
  bool isExpense = false,
  String? type,
  double? refundedAmount,
}) => ITransaction(
  id: id,
  agentId: 'a',
  branchId: 'b',
  status: status,
  isLoan: isLoan,
  transactionType: type ?? 'Sale',
  receiptType: receipt,
  paymentType: 'Cash',
  cashReceived: 0,
  customerChangeDue: 0,
  updatedAt: DateTime(2026, 12, 16),
  isIncome: !isExpense,
  isExpense: isExpense,
  subTotal: subTotal,
  refundedAmount: refundedAmount,
);

// One real 64,000 sale, six copies of it, training, proforma, an open
// ticket, a parked credit sale, a refunded 80,000 sale with its refund
// receipt (EBM), and a 50,000 sale refunded 20,000 without EBM (no NR).
final _day = [
  _tx('sale', 'NS'),
  for (var i = 0; i < 6; i++) _tx('copy$i', 'CS'),
  _tx('training', 'TS', subTotal: 5000),
  _tx('proforma', 'PS', subTotal: 7000),
  _tx('ticket', 'NS', subTotal: 250000, status: 'parked'),
  _tx('credit', 'NS', subTotal: 4000, status: 'parked', isLoan: true),
  _tx(
    'refunded',
    'NS',
    subTotal: 80000,
    status: 'refunded',
    refundedAmount: 80000,
  ),
  _tx('refund', 'NR', subTotal: 80000),
  _tx(
    'partly',
    'NS',
    subTotal: 50000,
    status: 'partially_refunded',
    refundedAmount: 20000,
  ),
];

void main() {
  test('exported Total Sales matches the Total Sales card', () {
    // 64,000 + 4,000 credit sale + the 30,000 kept of the partly refunded
    // sale; the full refund cancels its sale once, not twice.
    expect(reportSalesTotal(_day), 98000);
  });

  test('expenses and booking advances add nothing to sales', () {
    expect(
      reportSalesTotal([
        _tx('sale', 'NS', subTotal: 1000),
        _tx('rent', 'Cash Out', subTotal: 300, isExpense: true),
        _tx('advance', 'Cash In', subTotal: 9000, type: 'Booking advance'),
      ]),
      1000,
    );
  });

  test('only rows that count as sales give detailed lines', () {
    final counted = exportSalesCountedForTotals(_day).map((t) => t.id);
    expect(counted, ['sale', 'credit', 'partly']);
  });
}
