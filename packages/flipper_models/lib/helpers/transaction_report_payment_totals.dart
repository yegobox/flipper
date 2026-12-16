import 'package:flipper_models/helperModels/transaction_payment_sums.dart';
import 'package:flipper_models/helpers/sale_exchange.dart';
import 'package:flipper_services/constants.dart';
import 'package:supabase_models/supabase_models.dart';

/// An open ticket: parked and not a credit sale. It is money a customer has
/// not paid and may never pay, so the report lists it but never counts it as
/// sold. Parked credit sales (`isLoan`) are real sales; their unpaid balance
/// is reported as Owed.
bool isOpenTicketForReportTotals(ITransaction tx) =>
    tx.status == PARKED && tx.isLoan != true;

/// Receipts that are not money: copies of a receipt already counted (CS, CR)
/// and training or proforma documents (TS, TR, PS).
const _notMoneyReceiptTypes = {
  TransactionReceptType.CS,
  TransactionReceptType.CR,
  TransactionReceptType.TS,
  TransactionReceptType.TR,
  TransactionReceptType.PS,
};

/// How a Transaction Reports row counts toward the money totals (KPI cards,
/// export footer, the grid's signed amounts): 1 money in (a sale, Cash In) or
/// an expense, -1 money given back, 0 not money.
///
/// * Open tickets: not sold yet ([isOpenTicketForReportTotals]).
/// * Copies, training and proforma: RRA signs every Print copy as a new
///   COMPLETE row carrying the sale's full subTotal (TaxController), so
///   counting them sold the same goods again on every print.
/// * Refunds (NR) and item-exchange returns: money that went back.
int reportTotalsSign(ITransaction tx) {
  if (isOpenTicketForReportTotals(tx)) return 0;
  if (isExchangeReturn(tx)) return -1;
  final type = tx.receiptType?.trim().toUpperCase();
  if (type == TransactionReceptType.NR) return -1;
  if (_notMoneyReceiptTypes.contains(type)) return 0;
  return 1;
}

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
