import 'package:flipper_accounting/liquid_accounts.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_statement_service.dart';
import 'package:intl/intl.dart';

/// Liquid accounts POS sales/expenses can post to (see [accountingLiquidAccountCode]).
const bankLiquidAccountCodes = ['1020', '1030', '1010'];

/// The accounts that can be reconciled: Bank, Mobile money, and each bank or
/// wallet with its own account in [chart], where its SMS lines land.
List<String> reconcilableAccountCodes(List<Account> chart) => [
  kBankAccountCode,
  kMobileMoneyAccountCode,
  for (final provider in providerAccounts)
    if (chart.any((a) => a.code == provider.code)) provider.code,
];

/// Net movement an entry posts to [accountCode]: debits minus credits.
int bankMovement(JournalEntry entry, String accountCode) => entry.lines
    .where((l) => l.ac == accountCode)
    .fold<int>(0, (s, l) => s + l.dr - l.cr);

/// Journal search window for bank reconciliation: statement period ± buffer,
/// not the accounting UI month filter.
(DateTime start, DateTime end) bankRecJournalDateRange(ParsedStatement? meta) {
  final now = DateTime.now();
  if (meta?.periodStart != null && meta?.periodEnd != null) {
    var start = DateTime.tryParse(meta!.periodStart!);
    var end = DateTime.tryParse(meta.periodEnd!);
    if (start != null && end != null) {
      start = correctStatementYear(start, now);
      end = correctStatementYear(end, now);
      if (end.isBefore(start)) {
        end = DateTime(
          start.year,
          start.month,
          start.day,
        ).add(const Duration(days: 45));
      }
      return (
        DateTime(
          start.year,
          start.month,
          start.day,
        ).subtract(const Duration(days: 30)),
        DateTime(end.year, end.month, end.day).add(const Duration(days: 30)),
      );
    }
  }
  // No imported metadata: search the last twelve months.
  return (
    DateTime(now.year, now.month, now.day).subtract(const Duration(days: 365)),
    now,
  );
}

/// Bank-statement parsers often misread the year (e.g. 2024 on a 2026 stmt).
/// Nudge implausible years forward to the current calendar year.
DateTime correctStatementYear(DateTime date, DateTime now) {
  if (date.year >= now.year - 1) return date;
  return DateTime(now.year, date.month, date.day);
}

/// The date of [line] with its year, for an entry made from it. Only an SMS
/// line has one to go by: parsers misread a statement's, and it is not stored.
/// A statement line is from the last such day up to [now].
String bankLineEntryDate(BankLine line, DateTime now) {
  if (line.isFromSms && line.isoDate != null) return line.isoDate!;
  final day = DateFormat('MMM d', 'en_US').tryParse(line.date);
  if (day == null) return line.date;
  // The bank's day can be ahead of this computer's.
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final thisYear = DateTime(now.year, day.month, day.day);
  final dated = thisYear.isAfter(tomorrow)
      ? DateTime(now.year - 1, day.month, day.day)
      : thisYear;
  return DateFormat('yyyy-MM-dd', 'en_US').format(dated);
}

class BankMatchCandidate {
  const BankMatchCandidate(this.entry, this.accountCode);

  final JournalEntry entry;

  /// GL account the matching movement was found on (1020 bank, 1030 MoMo, …).
  final String accountCode;
}

/// Posted journal entries whose bank-side movement equals [line.amt].
/// Prefers account [primaryAccountCode] (1020); falls back to other liquid
/// accounts when POS posted to cash/MoMo instead of bank.
///
/// [otherLines] are the account's other statement lines. An entry one of them
/// is matched to is not offered again: two equal fees are two movements.
/// It still is when that line has other words: it may be this movement, read
/// from an SMS or from another import.
List<BankMatchCandidate> findBankMatchCandidates({
  required Iterable<JournalEntry> journal,
  required BankLine line,
  String primaryAccountCode = '1020',
  Iterable<BankLine> otherLines = const [],
}) {
  // Entry numbers can repeat, so each matched line takes one entry at most.
  final taken = <String, int>{};
  for (final other in otherLines) {
    if (other.matched &&
        other.je != null &&
        other.amt == line.amt &&
        other.desc == line.desc) {
      taken.update(other.je!, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  bool isTaken(JournalEntry entry) {
    final left = taken[entry.id] ?? 0;
    if (left == 0) return false;
    taken[entry.id] = left - 1;
    return true;
  }

  final posted = journal
      .where((e) => e.status == JournalStatus.posted && !isTaken(e))
      .toList();

  final primary = _matchesOnAccount(posted, line, primaryAccountCode);
  if (primary.isNotEmpty) {
    _sortByDateProximity(primary, line);
    return primary;
  }

  final fallback = <BankMatchCandidate>[];
  for (final code in bankLiquidAccountCodes) {
    if (code == primaryAccountCode) continue;
    fallback.addAll(_matchesOnAccount(posted, line, code));
  }
  _sortByDateProximity(fallback, line);
  return fallback;
}

List<BankMatchCandidate> _matchesOnAccount(
  List<JournalEntry> posted,
  BankLine line,
  String accountCode,
) {
  return [
    for (final entry in posted)
      if (bankMovement(entry, accountCode) == line.amt)
        BankMatchCandidate(entry, accountCode),
  ];
}

void _sortByDateProximity(List<BankMatchCandidate> candidates, BankLine line) {
  candidates.sort((a, b) {
    final ad = a.entry.date == line.date ? 0 : 1;
    final bd = b.entry.date == line.date ? 0 : 1;
    return ad.compareTo(bd);
  });
}

String bankRecJournalRangeLabel(DateTime start, DateTime end) {
  String fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  return '${fmt(start)} – ${fmt(end)}';
}

/// What a money account is called in the app: a bank or wallet with its own
/// account goes by its own name.
String liquidAccountLabel(String code) => switch (code) {
  '1020' => FlipperL10n.current.booksBank,
  '1030' => FlipperL10n.current.paymentMobileMoney,
  '1010' => FlipperL10n.current.cash,
  _ => providerAccountFor(code)?.providerLabel ?? code,
};
