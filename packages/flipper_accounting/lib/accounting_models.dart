import 'dart:async';

enum AccountType { asset, liability, equity, income, expense }

enum AccountNormal { debit, credit }

enum JournalStatus { posted, pending, draft }

class Account {
  const Account({
    required this.code,
    required this.name,
    required this.type,
    required this.sub,
    required this.normal,
    required this.bal,
    this.contra = false,
    this.note,
  });

  final String code;
  final String name;
  final AccountType type;
  final String sub;
  final AccountNormal normal;
  final int bal;
  final bool contra;
  final String? note;

  bool get isDebitNormal => normal == AccountNormal.debit;
}

class JournalLine {
  const JournalLine({required this.ac, this.dr = 0, this.cr = 0});

  final String ac;
  final int dr;
  final int cr;
}

/// Whether [a] and [b] book the same amounts to the same accounts, or with
/// [totalOnly] just the same total on both sides (a half-written entry does
/// not).
bool sameAmounts(
  Iterable<JournalLine> a,
  Iterable<JournalLine> b, {
  required bool totalOnly,
}) {
  if (totalOnly) {
    (int, int) totals(Iterable<JournalLine> lines) =>
        lines.fold((0, 0), (sum, line) => (sum.$1 + line.dr, sum.$2 + line.cr));
    return totals(a) == totals(b);
  }
  final difference = <String, int>{};
  void add(JournalLine line, int sign) => difference.update(
    line.ac,
    (sum) => sum + sign * (line.dr - line.cr),
    ifAbsent: () => sign * (line.dr - line.cr),
  );
  for (final line in a) {
    add(line, 1);
  }
  for (final line in b) {
    add(line, -1);
  }
  return difference.values.every((amount) => amount == 0);
}

class JournalEntry {
  const JournalEntry({
    required this.id,
    required this.date,
    required this.memo,
    required this.ref,
    required this.status,
    required this.src,
    required this.lines,
    this.uuid,
  });

  /// Human-readable entry number (e.g. JE-1047).
  final String id;
  final String date;
  final String memo;
  final String ref;
  final JournalStatus status;
  final String src;
  final List<JournalLine> lines;

  /// Postgres / Ditto document UUID when loaded from the ledger backend.
  final String? uuid;
}

class AgingRow {
  const AgingRow({
    required this.name,
    required this.inv,
    required this.current,
    required this.d30,
    required this.d60,
    required this.d90,
    this.partyId,
  });

  final String name;
  final String inv;
  final int current;
  final int d30;
  final int d60;
  final int d90;

  /// Canonical party id (transaction.customerId for AR, supplierId for AP).
  /// Debtors are keyed by this id when present; the free-text [name] is only
  /// a fallback for walk-in sales without a linked party record.
  final String? partyId;

  int get total => current + d30 + d60 + d90;
}

class TrendPoint {
  const TrendPoint({required this.m, required this.rev, required this.exp});

  final String m;
  final int rev;
  final int exp;
}

class BankLine {
  const BankLine({
    required this.date,
    required this.desc,
    required this.amt,
    required this.matched,
    this.je,
    this.id,
    this.source,
    this.isoDate,
  });

  final String date;
  final String desc;
  final int amt;
  final bool matched;
  final String? je;

  /// The stored row's id, when the line was read from the ledger. Updates
  /// must reuse it: a line written by the SMS Bridge (data-connector) has an
  /// id the statement-import scheme would not reproduce.
  final String? id;

  /// Who wrote the line: `sms` for the SMS Bridge, null for a statement
  /// import or a line created in Books.
  final String? source;

  /// `YYYY-MM-DD`, for comparing lines across sources ([date] is a label).
  final String? isoDate;

  bool get isFromSms => source == 'sms';

  BankLine copyWith({bool? matched, String? je}) => BankLine(
    date: date,
    desc: desc,
    amt: amt,
    matched: matched ?? this.matched,
    je: je ?? this.je,
    id: id,
    source: source,
    isoDate: isoDate,
  );
}

class VatInfo {
  const VatInfo({
    required this.rate,
    required this.outputVat,
    required this.inputVat,
    required this.dueDate,
    required this.totalSalesVatInclusive,
  });

  final double rate;
  final int outputVat;
  final int inputVat;
  final String dueDate;

  /// Sum of VAT-inclusive sale totals in the period (subtotal + output VAT).
  final int totalSalesVatInclusive;

  int get netPayable => outputVat - inputVat;
}

class JeTotals {
  const JeTotals({required this.dr, required this.cr, required this.balanced});

  final int dr;
  final int cr;
  final bool balanced;
}

class TrialBalanceRow {
  const TrialBalanceRow({
    required this.account,
    required this.dr,
    required this.cr,
  });

  final Account account;
  final int dr;
  final int cr;
}

class TrialBalanceResult {
  const TrialBalanceResult({
    required this.rows,
    required this.totDr,
    required this.totCr,
    required this.balanced,
  });

  final List<TrialBalanceRow> rows;
  final int totDr;
  final int totCr;
  final bool balanced;
}

class IncomeStatementResult {
  const IncomeStatementResult({
    required this.income,
    required this.discounts,
    required this.grossRevenue,
    required this.netRevenue,
    required this.cogs,
    required this.grossProfit,
    required this.opex,
    required this.totalOpex,
    required this.netIncome,
    required this.grossMargin,
    required this.netMargin,
  });

  final List<Account> income;
  final int discounts;
  final int grossRevenue;
  final int netRevenue;
  final int cogs;
  final int grossProfit;
  final List<Account> opex;
  final int totalOpex;
  final int netIncome;
  final double grossMargin;
  final double netMargin;
}

class BalanceSheetResult {
  const BalanceSheetResult({
    required this.currentAssets,
    required this.fixedAssets,
    required this.totalCurrentAssets,
    required this.totalFixedAssets,
    required this.totalAssets,
    required this.curLiab,
    required this.ltLiab,
    required this.totalCurLiab,
    required this.totalLtLiab,
    required this.totalLiab,
    required this.capital,
    required this.retainedOpening,
    required this.netIncome,
    required this.retainedClosing,
    required this.totalEquity,
    required this.totalLiabEquity,
  });

  final List<Account> currentAssets;
  final List<Account> fixedAssets;
  final int totalCurrentAssets;
  final int totalFixedAssets;
  final int totalAssets;
  final List<Account> curLiab;
  final List<Account> ltLiab;
  final int totalCurLiab;
  final int totalLtLiab;
  final int totalLiab;
  final int capital;
  final int retainedOpening;
  final int netIncome;
  final int retainedClosing;
  final int totalEquity;
  final int totalLiabEquity;
}

class AgeTotals {
  const AgeTotals({required this.buckets, required this.total});

  final Map<String, int> buckets;
  final int total;
}

class GlPosting {
  const GlPosting({
    required this.date,
    required this.jeId,
    required this.memo,
    required this.debit,
    required this.credit,
    required this.balance,
    this.jeUuid,
  });

  final String date;

  /// The entry's number, as shown. Not unique: posted documents number
  /// entries by the clock.
  final String jeId;

  /// The entry's unique id, when it has one. Identify an entry by
  /// `jeUuid ?? jeId`, as search does.
  final String? jeUuid;
  final String memo;
  final int debit;
  final int credit;
  final int balance;
}

/// Whether two journals hold exactly the same entries, field for field.
///
/// The ledger streams re-emit a fresh list on every Ditto change, including
/// ones that did not touch the journal Books is showing. Each fresh list
/// recomputed the opening balances, the account balances and every report
/// built on them, which held the UI isolate for seconds on a real journal.
/// Comparing every field (not an id or a count) means a stream that really
/// changed an amount, a status or a line is never dropped.
bool journalEntriesEqual(List<JournalEntry> a, List<JournalEntry> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (identical(x, y)) continue;
    if (x.id != y.id ||
        x.uuid != y.uuid ||
        x.date != y.date ||
        x.memo != y.memo ||
        x.ref != y.ref ||
        x.status != y.status ||
        x.src != y.src ||
        x.lines.length != y.lines.length) {
      return false;
    }
    for (var j = 0; j < x.lines.length; j++) {
      final l = x.lines[j];
      final m = y.lines[j];
      if (l.ac != m.ac || l.dr != m.dr || l.cr != m.cr) return false;
    }
  }
  return true;
}

/// Whether two charts of accounts are identical, field for field.
bool accountsEqual(List<Account> a, List<Account> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (identical(x, y)) continue;
    if (x.code != y.code ||
        x.name != y.name ||
        x.type != y.type ||
        x.sub != y.sub ||
        x.normal != y.normal ||
        x.bal != y.bal ||
        x.contra != y.contra ||
        x.note != y.note) {
      return false;
    }
  }
  return true;
}

extension DistinctUntilErrorStream<T> on Stream<T> {
  /// Like [Stream.distinct], but an error resets it.
  ///
  /// [Stream.distinct] keeps its last data event across an error, so a
  /// recovery equal to the data before the error was dropped and a provider
  /// built on the stream stayed in its error state. Here the first data event
  /// after an error is always delivered; errors pass through unchanged.
  Stream<T> distinctUntilError(bool Function(T previous, T next) equals) =>
      Stream<T>.eventTransformed(
        this,
        (sink) => _DistinctUntilErrorSink<T>(sink, equals),
      );
}

class _DistinctUntilErrorSink<T> implements EventSink<T> {
  _DistinctUntilErrorSink(this._out, this._equals);

  final EventSink<T> _out;
  final bool Function(T previous, T next) _equals;
  bool _hasPrevious = false;
  late T _previous;

  @override
  void add(T event) {
    if (_hasPrevious && _equals(_previous, event)) return;
    _hasPrevious = true;
    _previous = event;
    _out.add(event);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _hasPrevious = false;
    _out.addError(error, stackTrace);
  }

  @override
  void close() => _out.close();
}
