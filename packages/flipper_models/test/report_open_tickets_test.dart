import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter_test/flutter_test.dart';

ITransaction _txn({required String status, bool? isLoan}) => ITransaction(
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
  });
}
