import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter_test/flutter_test.dart';

ITransaction _txn({
  required String status,
  bool? isLoan,
  String? receiptType,
  String? exchangeId,
  double? refundedAmount,
}) => ITransaction(
  branchId: 'b1',
  status: status,
  transactionType: 'sale',
  paymentType: 'Cash',
  subTotal: 4000,
  cashReceived: 0,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  isLoan: isLoan,
  receiptType: receiptType,
  exchangeId: exchangeId,
  refundedAmount: refundedAmount,
  agentId: 'c1',
);

void main() {
  group('isOpenTicketForReportTotals', () {
    test('a parked ticket is not counted as sold', () {
      expect(isOpenTicketForReportTotals(_txn(status: PARKED)), isTrue);
      expect(
        isOpenTicketForReportTotals(_txn(status: PARKED, isLoan: false)),
        isTrue,
      );
    });

    test('a parked credit sale is a sale', () {
      expect(
        isOpenTicketForReportTotals(_txn(status: PARKED, isLoan: true)),
        isFalse,
      );
    });

    test('a completed sale is a sale', () {
      expect(isOpenTicketForReportTotals(_txn(status: COMPLETE)), isFalse);
    });

    test('open tickets stay listed in the report grid', () {
      final rows = transactionReportScopeFilter([
        _txn(status: COMPLETE),
        _txn(status: PARKED),
      ]);
      expect(rows, hasLength(2));
    });

    test('refunded sales stay listed in the report grid', () {
      final rows = transactionReportScopeFilter([
        _txn(status: 'refunded', refundedAmount: 4000),
        _txn(status: 'partially_refunded', refundedAmount: 1000),
        _txn(status: PENDING),
      ]);
      expect(rows.map((t) => t.status), ['refunded', 'partially_refunded']);
    });
  });

  group('reportTotalsSign', () {
    int sign(String type, {String status = COMPLETE, String? exchangeId}) =>
        reportTotalsSign(
          _txn(status: status, receiptType: type, exchangeId: exchangeId),
        );

    test('a sale counts', () {
      expect(sign('NS'), 1);
      expect(reportTotalsSign(_txn(status: COMPLETE)), 1);
    });

    test('an exchange return counts negative', () {
      expect(sign('NR', exchangeId: 'x1'), -1);
    });

    test('a refund is taken off its sale once, not again by its NR', () {
      // The NR receipt (EBM) adds nothing: its sale is marked refunded.
      expect(sign('NR'), 0);
      expect(isMoneyBackRow(_txn(status: COMPLETE, receiptType: 'NR')), isTrue);
      // A fully refunded sale counts nothing.
      final full = _txn(status: 'refunded', refundedAmount: 4000);
      expect(reportTotalsSign(full), 0);
      expect(reportCountedSubTotal(full), 0);
      // Refunded with no amount recorded: refunded whole.
      expect(reportTotalsSign(_txn(status: 'refunded')), 0);
      // A partly refunded sale counts what the customer kept.
      final partly = _txn(status: 'partially_refunded', refundedAmount: 1500);
      expect(reportTotalsSign(partly), 1);
      expect(reportCountedSubTotal(partly), 2500);
      expect(isMoneyBackRow(partly), isFalse);
    });

    test('copies, training and proforma are not money', () {
      for (final t in ['CS', 'CR', 'TS', 'TR', 'PS']) {
        expect(sign(t), 0, reason: t);
      }
    });

    test('an open ticket is not money whatever its type', () {
      expect(sign('NS', status: PARKED), 0);
    });
  });
}
