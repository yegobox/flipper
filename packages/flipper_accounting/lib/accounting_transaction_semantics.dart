/// Flipper POS transaction status + field semantics for the Books module.
///
/// POS stores lowercase statuses (`completed`, `parked`) per
/// `flipper_services/constants.dart`. Reports and data-connector use the same
/// values. Books must accept both legacy uppercase fixtures and live data.
library;

import 'package:flipper_services/payment_methods.dart';

/// Status after a finalized sale (fully paid or parked as loan/credit).
const accountingSaleStatusCompleted = 'completed';
const accountingSaleStatusParked = 'parked';

const _completedSaleStatuses = {
  accountingSaleStatusCompleted,
  'complete', // legacy alias
  // Ticket Review + Handover workflow (opt-in, `flipper_services/constants.dart`
  // PENDING_REVIEW / AWAITING_HANDOVER): payment/tax signing already happened
  // at the same moment it does for a normal sale — only the ticket's
  // visibility in the POS Tickets list is deferred until reviewed/handed
  // over. Revenue must still be recognized at payment time, not deferred.
  'pendingreview',
  'awaitinghandover',
};

/// Normalizes [raw] to lowercase trimmed string (empty when null).
String accountingTxnStatus(dynamic raw) =>
    raw?.toString().trim().toLowerCase() ?? '';

/// True when [txn] is a finalized POS sale/expense row Books should include.
///
/// `parked` is ambiguous in the POS: it is both a held ticket (cart saved to
/// finish later — NOT a sale) and a credit sale awaiting payment. Only the
/// loan form is an accounting event; recognizing plain held tickets would
/// post revenue and cash that were never earned or received.
bool isAccountingRecognizedTransaction(Map<String, dynamic> txn) {
  if (isPurchaseExpenseMirror(txn)) return false;
  final sub = _amount(txn, 'sub_total', 'subTotal');
  if (sub <= 0) return false;
  final status = accountingTxnStatus(txn['status']);
  if (_completedSaleStatuses.contains(status)) return true;
  if (status == accountingSaleStatusParked) return isAccountingLoan(txn);
  return false;
}

/// `receiptType` of the expense row written when a supplier purchase is
/// approved, so it shows with other expenses (Cashbook, dashboard).
const String purchaseExpenseReceiptType = 'Purchase';

/// The purchase posted its own journal entry (Dr Inventory/VAT, Cr cash/AP);
/// posting its expense mirror too would credit cash twice. Mirrored in the
/// data-connector poster (`accounting/semantics.rs`).
bool isPurchaseExpenseMirror(Map<String, dynamic> txn) =>
    (txn['receipt_type'] ?? txn['receiptType'])
        ?.toString()
        .trim()
        .toLowerCase() ==
    purchaseExpenseReceiptType.toLowerCase();

bool isAccountingExpense(Map<String, dynamic> txn) =>
    txn['is_expense'] == true || txn['isExpense'] == true;

/// True for a Cash Book "Cash In": money put into the business outside a sale
/// (owner top-up, loan received, debt repaid). It is not revenue; the ledger
/// books it Dr money account / Cr 3010 Owner's Capital.
///
/// `receiptType` decides. Rows saved before Flipper stamped it carry `NS` (or
/// nothing) and the movement name in `transactionType`, accepted only when
/// `isExpense` agrees. Mirrors `semantics::cash_movement` in the
/// data-connector, which posts the entry.
bool isAccountingCashIn(Map<String, dynamic> txn) {
  final id = (txn['_id'] ?? txn['id'])?.toString().trim() ?? '';
  // Purchase expense mirrors written by the purchase flow.
  if (id.startsWith('purchase_exp_') || id.startsWith('bill_pay_')) {
    return false;
  }
  final receiptType = (txn['receiptType'] ?? txn['receipt_type'])
      ?.toString()
      .trim();
  if (receiptType == 'Cash In') return true;
  if (receiptType != null && receiptType != 'NS') return false;
  final transactionType = (txn['transactionType'] ?? txn['transaction_type'])
      ?.toString()
      .trim();
  return transactionType == 'Cash In' && !isAccountingExpense(txn);
}

bool isAccountingLoan(Map<String, dynamic> txn) =>
    txn['is_loan'] == true || txn['isLoan'] == true;

int accountingRemainingBalance(Map<String, dynamic> txn) =>
    _amount(txn, 'remaining_balance', 'remainingBalance');

int accountingSubTotal(Map<String, dynamic> txn) =>
    _amount(txn, 'sub_total', 'subTotal');

int accountingTaxAmount(Map<String, dynamic> txn) =>
    _amount(txn, 'tax_amount', 'taxAmount');

/// Open receivable: loan/credit sale with an outstanding balance.
bool isOpenReceivable(Map<String, dynamic> txn) {
  if (isAccountingExpense(txn)) return false;
  if (!isAccountingRecognizedTransaction(txn)) return false;
  if (!isAccountingLoan(txn)) return false;
  return accountingRemainingBalance(txn) > 0;
}

/// Open payable: expense with unpaid vendor balance.
bool isOpenPayable(Map<String, dynamic> txn) {
  if (!isAccountingExpense(txn)) return false;
  if (!isAccountingRecognizedTransaction(txn)) return false;
  return accountingRemainingBalance(txn) > 0;
}

/// A transaction aging can use: an open receivable or an open payable.
/// Top-level, so it can run on the isolate that parses a big result.
bool isOpenAccountingBalance(Map<String, dynamic> txn) =>
    isOpenReceivable(txn) || isOpenPayable(txn);

/// Cash/collected portion of a sale (accrual: subtotal minus open balance).
int accountingCollectedAmount(Map<String, dynamic> txn) {
  final sub = accountingSubTotal(txn);
  if (sub <= 0) return 0;
  if (!isAccountingLoan(txn)) return sub;
  final remaining = accountingRemainingBalance(txn);
  if (remaining <= 0) return sub;
  return (sub - remaining).clamp(0, sub);
}

/// Liquid account code for the collected portion (1010/1020/1030).
String accountingLiquidAccountCode(Map<String, dynamic> txn) {
  final payType = (txn['payment_type'] ?? txn['paymentType'] ?? 'CASH')
      .toString();
  if (isMobileMoneyTender(payType)) return '1030';
  final p = payType.toLowerCase();
  // Before the credit check: `DEBIT&CREDIT CARD` contains "credit" but is
  // settled into the bank, not a receivable.
  if (p.contains('bank') || p.contains('card') || p.contains('transfer')) {
    return '1020';
  }
  // CREDIT tender does not map to a liquid account — caller uses AR instead.
  if (p.contains('credit') || p.contains('loan')) return '1010';
  return '1010';
}

int _amount(Map<String, dynamic> row, String snake, String camel) {
  final v = row[snake] ?? row[camel];
  if (v == null) return 0;
  if (v is num) return v.round();
  return int.tryParse(v.toString()) ?? 0;
}
