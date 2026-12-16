import 'package:flipper_dashboard/data_view_reports/DynamicDataSource.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/export/report_balance_due_test.dart

// No remainingBalance given: the model defaults it to the whole subTotal,
// as TaxController's copy and refund rows were saved.
ITransaction _tx(
  String receipt, {
  String status = 'completed',
  bool? isLoan,
  double? remainingBalance,
  double? refundedAmount,
}) => ITransaction(
  agentId: 'a',
  branchId: 'b',
  status: status,
  isLoan: isLoan,
  transactionType: 'Sale',
  receiptType: receipt,
  paymentType: 'Cash',
  cashReceived: 32000,
  customerChangeDue: 0,
  updatedAt: DateTime(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  subTotal: 32000,
  remainingBalance: remainingBalance,
  refundedAmount: refundedAmount,
);

void main() {
  test('copies, training, proforma and refunds owe nothing', () {
    for (final t in ['CS', 'CR', 'TS', 'TR', 'PS', 'NR']) {
      expect(reportBalanceDue(_tx(t)), 0, reason: t);
    }
  });

  test('a refunded sale owes nothing', () {
    expect(
      reportBalanceDue(_tx('NS', status: 'refunded', refundedAmount: 32000)),
      0,
    );
    expect(
      reportBalanceDue(
        _tx('NS', status: 'partially_refunded', refundedAmount: 2000),
      ),
      0,
    );
  });

  test('a credit sale and an open ticket keep their balance', () {
    expect(
      reportBalanceDue(
        _tx('NS', status: 'parked', isLoan: true, remainingBalance: 12000),
      ),
      12000,
    );
    expect(reportBalanceDue(_tx('NS', status: 'parked')), 32000);
  });

  test('a paid sale owes nothing; an unpaid part is shown', () {
    expect(reportBalanceDue(_tx('NS', remainingBalance: 0)), 0);
    expect(reportBalanceDue(_tx('NS', remainingBalance: 5000)), 5000);
  });
}
