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

/// Statuses a refund gives the sale it refunds (TransactionRefundService,
/// since June 2026): with or without EBM, the refund is recorded on the sale
/// itself, with the amount given back in [ITransaction.refundedAmount].
const reportRefundedSaleStatuses = {'refunded', 'partially_refunded'};

/// A sale that money was given back for, fully or in part.
bool isRefundedSale(ITransaction tx) =>
    reportRefundedSaleStatuses.contains(tx.status?.trim().toLowerCase());

/// A row that records money going back to a customer: a refund receipt (NR)
/// or an item-exchange return. The grid shows its amount negative.
bool isMoneyBackRow(ITransaction tx) =>
    isExchangeReturn(tx) ||
    tx.receiptType?.trim().toUpperCase() == TransactionReceptType.NR;

/// The amount a counted row adds to the totals, before its sign: its
/// subTotal, or for a refunded sale only what the customer kept (nothing for
/// a full refund; a refunded sale with no amount recorded was refunded whole).
double reportCountedSubTotal(ITransaction tx) {
  final subTotal = tx.subTotal ?? 0.0;
  if (!isRefundedSale(tx)) return subTotal;
  final kept = subTotal - (tx.refundedAmount ?? subTotal);
  return kept > 0.01 ? kept : 0.0;
}

/// How a Transaction Reports row counts toward the money totals (KPI cards,
/// export footer, the grid's signed amounts): 1 money in (a sale, Cash In) or
/// an expense, -1 money given back, 0 not money. A counted row adds
/// [reportCountedSubTotal].
///
/// * Open tickets: not sold yet ([isOpenTicketForReportTotals]).
/// * Copies, training and proforma: RRA signs every Print copy as a new
///   COMPLETE row carrying the sale's full subTotal (TaxController), so
///   counting them sold the same goods again on every print.
/// * Refunds: the refunded sale counts only what was kept, so its refund
///   receipt (NR, EBM only) adds nothing more. Without EBM there is no NR,
///   only the refunded sale. Counting both took the refund off twice.
/// * Item-exchange returns: money that went back. The exchange never
///   changes the original sale, which still counts whole.
int reportTotalsSign(ITransaction tx) {
  if (isOpenTicketForReportTotals(tx)) return 0;
  if (isExchangeReturn(tx)) return -1;
  final type = tx.receiptType?.trim().toUpperCase();
  if (type == TransactionReceptType.NR) return 0;
  if (_notMoneyReceiptTypes.contains(type)) return 0;
  if (isRefundedSale(tx) && reportCountedSubTotal(tx) <= 0) return 0;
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
