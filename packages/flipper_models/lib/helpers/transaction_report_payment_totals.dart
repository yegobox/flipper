import 'package:flipper_models/helperModels/transaction_payment_sums.dart';
import 'package:flipper_services/constants.dart';
import 'package:supabase_models/supabase_models.dart';

/// An open ticket: parked and not a credit sale. It is money a customer has
/// not paid and may never pay, so the report lists it but never counts it as
/// sold. Parked credit sales (`isLoan`) are real sales; their unpaid balance
/// is reported as Owed.
bool isOpenTicketForReportTotals(ITransaction tx) =>
    tx.status == PARKED && tx.isLoan != true;

/// Payment breakdown for Transaction Reports KPIs / exports (Cash vs CREDIT).
double transactionReportByHandForTotals(
  ITransaction tx,
  TransactionPaymentSums? sums,
) {
  if (sums == null || !sums.hasAnyRecord) {
    return tx.cashReceived ?? 0.0;
  }
  return sums.byHand;
}

double transactionReportCreditForTotals(
  ITransaction tx,
  TransactionPaymentSums? sums,
) {
  if (sums == null || !sums.hasAnyRecord) return 0.0;
  return sums.credit;
}
