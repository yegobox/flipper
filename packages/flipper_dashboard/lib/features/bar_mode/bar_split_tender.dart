import 'package:flipper_dashboard/utils/split_tender.dart';
import 'package:flipper_models/helperModels/sale_completion_helpers.dart';
import 'package:flipper_services/payment_methods.dart';

export 'package:flipper_dashboard/utils/split_tender.dart';

/// Bar mode's own cash spelling; [canonicalPaymentMethod] keeps it as is.
const String kBarCash = 'Cash';

/// The card tender, spelled as the POS picker stores it (RRA `05`).
const String kBarCard = 'DEBIT&CREDIT CARD';

/// The part of a split bill the customer owes, spelled as the POS stores a
/// credit tender on payment rows.
const String kBarCredit = 'CREDIT';

/// The settle screen's name for the credit option; payment rows say
/// [kBarCredit].
const String kBarCreditOption = 'Credit';

/// The payment-row tender for a settle-screen [method].
String barTenderOfMethod(String method) =>
    method == kBarCreditOption ? kBarCredit : method;

/// The settle-screen method for a payment-row [tender].
String barMethodOfTender(String tender) =>
    tender == kBarCredit ? kBarCreditOption : tender;

/// The tenders a table can be settled with, in picker order.
const List<String> barSettleMethods = [kBarCash, kMobileMoney, kBarCard];

/// The tenders a split bill can carry: the settle tenders plus credit, so part
/// is paid now and the rest is owed, as on a POS split sale.
const List<String> barSplitMethods = [...barSettleMethods, kBarCredit];

const double _creditEpsilon = 0.01;

bool _isCredit(String method) => method.toUpperCase() == kBarCredit;

/// What the customer leaves owing on this split; zero when nothing is on
/// credit.
double barSplitCreditPart(SplitSummary summary) {
  final owed = summary.paymentLines
      .where((l) => _isCredit(l.method))
      .fold<double>(0, (s, l) => s + l.amount);
  return owed > _creditEpsilon ? owed : 0;
}

/// What is paid now on a split with a credit part: everything but the credit.
double barSplitPaidNow(SplitSummary summary) => summary.paymentLines
    .where((l) => !_isCredit(l.method))
    .fold<double>(0, (s, l) => s + l.amount);

/// A split with a credit part can be confirmed once it adds up and gives no
/// change: handing change back while lending makes no sense.
bool barSplitCreditCanConfirm(SplitSummary summary) =>
    summary.canConfirm && summary.change <= _creditEpsilon;

/// The payment rows a tab goes on credit with, against its [total] read fresh
/// from the lines.
///
/// [split] is null for a tab put wholly on credit. Otherwise the money paid now
/// is kept as typed and credit takes whatever is left, so a round added while
/// the settle screen was open lands on the debt, not on the cash. Null when
/// the money paid now already covers the bill: nothing is left to owe.
List<PaymentLineForSaleCompletion>? barCreditPayments({
  required double total,
  List<PaymentLineForSaleCompletion>? split,
}) {
  if (split == null) {
    return [PaymentLineForSaleCompletion(amount: total, method: kBarCredit)];
  }
  final paidNow = [
    for (final line in split)
      if (!_isCredit(line.method) && line.amount > _creditEpsilon) line,
  ];
  final paid = paidNow.fold<double>(0, (s, l) => s + l.amount);
  final owed = total - paid;
  if (owed <= _creditEpsilon) return null;
  return [
    ...paidNow,
    PaymentLineForSaleCompletion(amount: owed, method: kBarCredit),
  ];
}
