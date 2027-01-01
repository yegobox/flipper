import 'dart:math';

import 'package:flipper_accounting/bill_payments.dart' show BillBalance;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';

/// VAT-exclusive line totals (18% Rwanda standard).
DocTotals docTotals(List<DocLine> lines, {double rate = 0.18}) {
  var subtotal = 0;
  for (final l in lines) {
    subtotal += (l.qty * l.price).round();
  }
  final vat = (subtotal * rate).round();
  return DocTotals(subtotal: subtotal, vat: vat, total: subtotal + vat);
}

/// Grand total of a document: the stored total when present, else derived
/// from its lines.
int docGrandTotal(AccountingDocument doc) {
  if (doc.total != null) return doc.total!;
  // Purchase bill lines carry VAT-inclusive prices: adding 18% would
  // overstate them.
  if (doc.purchaseId != null) {
    var sum = 0;
    for (final l in doc.lines) {
      sum += (l.qty * l.price).round();
    }
    return sum;
  }
  return docTotals(doc.lines).total;
}

/// Still owed on a document; never negative.
int docBalance(AccountingDocument doc) {
  if (doc.status == DocStatus.paid) return 0;
  final left = docGrandTotal(doc) - doc.amountPaid;
  return left < 0 ? 0 : left;
}

/// Sent, part-paid or overdue documents with money still owed.
bool docIsOpen(AccountingDocument doc) =>
    !doc.isLegacyPurchaseBill &&
    (doc.status == DocStatus.sent ||
        doc.status == DocStatus.partiallyPaid ||
        doc.status == DocStatus.overdue) &&
    docBalance(doc) > 0;

/// Whether a document can take a payment. Drafts cannot: nothing is owed yet
/// (a declined purchase deletes its bill), and nothing is in the ledger.
bool docCanBePaid(AccountingDocument doc) =>
    doc.status != DocStatus.paid && doc.status != DocStatus.draft;

/// Whether money was recorded on [doc].
bool docHasPayments(AccountingDocument doc) =>
    doc.status == DocStatus.paid || doc.amountPaid > 0;

/// What is paid on [doc] (null: a new one) once its total is [total] and
/// [received] more has come in. A document marked paid before the amount was
/// kept counts as paid in full, so raising its total leaves only the rest.
BillBalance docPaid(
  AccountingDocument? doc, {
  required int total,
  int received = 0,
}) {
  if (doc == null) return BillBalance(total: total, paidLater: received);
  final paid = doc.status == DocStatus.paid
      ? max(doc.amountPaid, docGrandTotal(doc))
      : doc.amountPaid;
  final later = max(0, doc.amountPaid - doc.paidUpfront);
  return BillBalance(
    total: total,
    paidUpfront: paid - later,
    paidLater: later + received,
  );
}

/// [doc] with [amountPaid] taken from its payment records: what was paid
/// upfront plus every synced payment. The cached field on the document can
/// lag when two devices pay offline, so the larger of the two wins.
AccountingDocument withPaymentsApplied(
  AccountingDocument doc,
  int paymentsTotal,
) {
  final derived = doc.paidUpfront + paymentsTotal;
  return derived > doc.amountPaid ? doc.copyWith(amountPaid: derived) : doc;
}

/// A posted bill nobody can call paid or unpaid
/// (see [AccountingDocument.isLegacyPurchaseBill]).
bool docPaymentUnknown(AccountingDocument doc) =>
    doc.isLegacyPurchaseBill && doc.status == DocStatus.sent;

String docStatusLabel(AccountingDocument doc) => switch (doc.status) {
  DocStatus.draft => FlipperL10n.current.booksDraft,
  DocStatus.sent when docPaymentUnknown(doc) =>
    FlipperL10n.current.importPurchaseRecorded,
  DocStatus.sent => FlipperL10n.current.booksStatusUnpaid,
  DocStatus.partiallyPaid => FlipperL10n.current.booksStatusPartPaid,
  DocStatus.paid => FlipperL10n.current.booksStatusPaid,
  DocStatus.overdue => FlipperL10n.current.booksStatusOverdue,
};

/// Parses a document date, which is stored as `d MMM y` ("2 Dec 2026") or as
/// ISO ("2026-12-02"). Null when it is neither.
DateTime? parseDocDate(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final iso = DateTime.tryParse(s);
  if (iso != null) return iso;
  // "2 Dec 2026". Parsed by hand: building a DateFormat per row made sorting
  // thousands of documents take a second.
  final parts = s.split(RegExp(r'\s+'));
  if (parts.length != 3) return null;
  final day = int.tryParse(parts[0]);
  if (parts[1].length < 3) return null;
  final month = _months.indexOf(parts[1].toLowerCase().substring(0, 3)) + 1;
  final year = int.tryParse(parts[2]);
  if (day == null || year == null || month == 0) return null;
  return DateTime(year, month, day);
}

const _months = [
  'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
  'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
];

/// Columns of the Bills / Invoices table that can be sorted.
enum DocSortColumn { number, party, date, due, status, amount }

/// [docs] sorted by [column]. Ties (and rows without a value) keep their
/// original order, so a sort never shuffles equal rows between rebuilds.
/// Each row's key is computed once, not per comparison.
List<AccountingDocument> sortDocuments(
  List<AccountingDocument> docs,
  DocSortColumn column, {
  required bool ascending,
}) {
  final keyed = <({AccountingDocument doc, int index, Comparable<Object> key})>[
    for (var i = 0; i < docs.length; i++)
      (doc: docs[i], index: i, key: _sortKey(docs[i], column)),
  ];
  keyed.sort((a, b) {
    final c = a.key.compareTo(b.key);
    if (c != 0) return ascending ? c : -c;
    return a.index.compareTo(b.index);
  });
  return [for (final k in keyed) k.doc];
}

Comparable<Object> _sortKey(AccountingDocument d, DocSortColumn c) =>
    switch (c) {
      DocSortColumn.number => _numberKey(d.id),
      DocSortColumn.party => d.who.toLowerCase(),
      DocSortColumn.date =>
        parseDocDate(d.date)?.millisecondsSinceEpoch ?? -1 << 52,
      DocSortColumn.due =>
        parseDocDate(d.due)?.millisecondsSinceEpoch ?? -1 << 52,
      DocSortColumn.status => d.status.index,
      DocSortColumn.amount => docGrandTotal(d),
    };

/// "BILL-14" sorts after "BILL-2": compare the number, then the text.
Comparable<Object> _numberKey(String id) {
  final n = int.tryParse(id.replaceAll(RegExp(r'\D'), '')) ?? 0;
  return '${n.toString().padLeft(12, '0')}|${id.toLowerCase()}';
}

/// Whether [d] belongs under the status [tab].
bool docMatchesTab(AccountingDocument d, DocTabFilter tab) => switch (tab) {
  DocTabFilter.all => true,
  DocTabFilter.draft => d.status == DocStatus.draft,
  DocTabFilter.sent =>
    d.status == DocStatus.partiallyPaid ||
        (d.status == DocStatus.sent && !docPaymentUnknown(d)),
  DocTabFilter.overdue => d.status == DocStatus.overdue,
  DocTabFilter.paid => d.status == DocStatus.paid,
};

/// Whether [d] matches the typed table search (number or party name).
bool docMatchesQuery(AccountingDocument d, String lowerQuery) =>
    lowerQuery.isEmpty ||
    d.id.toLowerCase().contains(lowerQuery) ||
    d.who.toLowerCase().contains(lowerQuery);

/// How many of [docs] fall under each status tab, in one pass.
Map<DocTabFilter, int> docTabCounts(List<AccountingDocument> docs) {
  final counts = {for (final t in DocTabFilter.values) t: 0};
  for (final d in docs) {
    for (final t in DocTabFilter.values) {
      if (docMatchesTab(d, t)) counts[t] = counts[t]! + 1;
    }
  }
  return counts;
}

String nextDocumentId(DocKind kind, List<AccountingDocument> docs) {
  final prefix = kind == DocKind.invoice ? 'INV-' : 'BILL-';
  var max = 0;
  for (final d in docs) {
    final digits = d.id.replaceAll(RegExp(r'\D'), '');
    final n = int.tryParse(digits) ?? 0;
    if (n > max) max = n;
  }
  return '$prefix${max + 1}';
}
