import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/cash_movement_rules.dart';
import 'package:flipper_models/helpers/transaction_report_payment_totals.dart';
import 'package:flipper_services/constants.dart';

/// Whether [tx] should drive **sales** Excel/PDF (summary + PLU), not the Expenses sheet.
///
/// Cash book completions should set [IT.isExpense] and [IT.receiptType], but some rows
/// (sync/legacy) only have one of them — treat Cash In / Cash Out receipts as non-sale.
bool transactionIsReportExportSale(ITransaction tx) {
  if (tx.isExpense == true) return false;
  final rt = tx.receiptType;
  if (rt == TransactionType.cashIn || rt == TransactionType.cashOut) {
    return false;
  }
  return true;
}

/// Transaction Reports on-screen data includes expenses (cash out, etc.).
/// Excel/PDF **sales** sheets and PLU detail must use only real sale transactions.
List<ITransaction> exportSalesTransactionsOnly(
  List<ITransaction> reportTransactions,
) {
  return reportTransactions.where(transactionIsReportExportSale).toList();
}

/// Sales rows whose lines and amounts count toward exported totals
/// ([reportTotalsSign] > 0). Open tickets, receipt copies, training,
/// proforma, refund receipts and fully refunded sales stay listed on the sales
/// sheet but add no lines to Total Sales Lines or to the profit built from
/// them.
List<ITransaction> exportSalesCountedForTotals(List<ITransaction> exportSales) {
  return exportSales.where((t) => reportTotalsSign(t) > 0).toList();
}

/// Total sales of exported rows, the same figure as the Total Sales card:
/// sales add (a refunded sale only what the customer kept), exchange returns
/// take off, and expenses, hotel booking advances, open tickets, copies,
/// training, proforma and refund receipts add nothing.
double reportSalesTotal(Iterable<ITransaction> transactions) {
  return transactions.fold<double>(0.0, (sum, t) {
    if (t.isExpense == true) return sum;
    if (isBookingAdvanceMovement(
      transactionType: t.transactionType,
      receiptType: t.receiptType,
      categoryId: t.categoryId,
    )) {
      return sum;
    }
    final sign = reportTotalsSign(t);
    if (sign == 0) return sum;
    final st = reportCountedSubTotal(t);
    return sign < 0 ? sum - st.abs() : sum + st;
  });
}

/// Cash Book money-in rows of the report, for the export's Cash In sheet.
/// The same rows the Net Profit card adds (`periodCashIn`), so the exported
/// Final Net Profit and the screen agree. Hotel booking advances are left
/// out, as there: money owed to a guest is not profit.
List<ITransaction> exportCashInTransactionsOnly(
  List<ITransaction> reportTransactions,
) {
  return reportTransactions
      .where(
        (tx) =>
            tx.receiptType == TransactionType.cashIn &&
            !isBookingAdvanceMovement(
              transactionType: tx.transactionType,
              receiptType: tx.receiptType,
              categoryId: tx.categoryId,
            ),
      )
      .toList();
}

/// The expense rows the export lists and totals: every expense except a hotel
/// booking advance applied or refunded, which pays back money owed to a guest
/// rather than spending any.
List<ITransaction> exportExpenseTransactionsOnly(
  List<ITransaction> expenseTransactions,
) {
  return expenseTransactions
      .where(
        (tx) => !isBookingAdvanceMovement(
          transactionType: tx.transactionType,
          receiptType: tx.receiptType,
          categoryId: tx.categoryId,
        ),
      )
      .toList();
}

/// Restrict payment-sum map to [transactions] (e.g. sales-only subset).
Map<String, TransactionPaymentSums> exportPaymentSumsSubsetForTransactions(
  Map<String, TransactionPaymentSums>? full,
  List<ITransaction> transactions,
) {
  if (full == null || full.isEmpty) return {};
  final ids = {for (final t in transactions) t.id.toString()};
  return {
    for (final e in full.entries)
      if (ids.contains(e.key)) e.key: e.value,
  };
}

/// True when this PLU row is a cash book utility line (not product sale).
bool isCashMovementPluLine(TransactionItem item) {
  final code = item.itemCd;
  if (code != null && code.isNotEmpty) {
    final compact = code.toUpperCase().replaceAll(' ', '');
    if (compact.startsWith('CASH-OUT') || compact.startsWith('CASH-IN')) {
      return true;
    }
  }
  final trimmed = item.name.trim();
  if (trimmed == TransactionType.cashOut || trimmed == TransactionType.cashIn) {
    return true;
  }
  return false;
}

/// Drop cash In/Out utility lines (e.g. grid fallback when txn flags are incomplete).
List<TransactionItem> stripCashMovementPluLines(List<TransactionItem> items) {
  return items.where((i) => !isCashMovementPluLine(i)).toList();
}

/// The lines of a detailed export: only those of [exportSales] rows that count
/// as sales ([exportSalesCountedForTotals]), loaded by [loadLines] and, if that
/// finds none, by [fallback]. Empty when no row counts (a day of only training
/// sales, say): callers must keep it empty, never fill it with the grid's or
/// every sale's lines, which include rows that don't count.
Future<List<TransactionItem>> countedSalesExportLines(
  List<ITransaction> exportSales, {
  required Future<List<TransactionItem>> Function(List<ITransaction> counted)
  loadLines,
  Future<List<TransactionItem>> Function(List<ITransaction> counted)? fallback,
}) async {
  final counted = exportSalesCountedForTotals(exportSales);
  if (counted.isEmpty) return const [];
  var lines = exportPluItemsSalesOnly(await loadLines(counted), counted);
  if (lines.isEmpty && fallback != null) {
    lines = exportPluItemsSalesOnly(await fallback(counted), counted);
  }
  return lines;
}

/// Thrown by a detailed export with no lines to list
/// ([countedSalesExportLines] came back empty).
const noLineItemsToExport = 'no_line_items';

/// Whether an export failed only because it had no lines to list.
bool isNoLineItemsToExport(Object error) =>
    error is StateError && error.message == noLineItemsToExport;

/// Detailed PLU lines belonging to sale transactions only, ordered like the
/// POS cart and detailed report grid: sales follow [exportSales] order (newest
/// receipt first), lines within each sale use [sortTransactionItemLinesNewestFirst].
///
/// The bulk [transactionItemsForIds] query has no ORDER BY, so without this the
/// rows come back in arbitrary Ditto-document order.
List<TransactionItem> exportPluItemsSalesOnly(
  List<TransactionItem> items,
  List<ITransaction> exportSales,
) {
  final saleIds = {for (final t in exportSales) t.id.toString()};

  final byTransactionId = <String, List<TransactionItem>>{};
  for (final item in items) {
    if (isCashMovementPluLine(item)) continue;
    final tid = item.transactionId?.toString();
    if (tid == null || !saleIds.contains(tid)) continue;
    byTransactionId.putIfAbsent(tid, () => []).add(item);
  }

  final ordered = <TransactionItem>[];
  for (final sale in exportSales) {
    final tid = sale.id.toString();
    final lines = byTransactionId[tid];
    if (lines == null || lines.isEmpty) continue;
    ordered.addAll(sortTransactionItemLinesNewestFirst(lines));
  }
  return ordered;
}

/// The Transaction Report summary footer: every row of the page, expenses
/// counted negative. Hotel booking advances keep their rows but stay out of
/// the total, as they stay out of the Total Sales card: money owed to a guest
/// is not a sale, and the stay is counted once, at checkout. Rows follow
/// [reportTotalsSign], like the Total Sales card: open tickets, copies,
/// training, proforma and refund receipts are listed but not totalled; a
/// refunded sale counts what was kept; exchange returns count negative.
double reportSummaryFooterTotal(Iterable<ITransaction> transactions) {
  return transactions.fold<double>(0.0, (sum, t) {
    final sign = reportTotalsSign(t);
    if (sign == 0) return sum;
    if (isBookingAdvanceMovement(
      transactionType: t.transactionType,
      receiptType: t.receiptType,
      categoryId: t.categoryId,
    )) {
      return sum;
    }
    final st = reportCountedSubTotal(t);
    if (t.isExpense == true || sign < 0) return sum - st.abs();
    return sum + st;
  });
}
