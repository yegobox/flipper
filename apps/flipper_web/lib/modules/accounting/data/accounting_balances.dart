import 'package:flutter/foundation.dart';
import 'package:flipper_accounting/liquid_accounts.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';

/// Applies posted journal lines to COA templates and returns accounts with balances.
///
/// [opening] is what each account carried into the period (see
/// [openingBalances]); it is added on top of the COA's own opening amount.
List<Account> accountsWithBalances(
  List<Account> coa,
  List<JournalEntry> entries, {
  Map<String, int> opening = const {},
}) {
  final normalByCode = {for (final a in coa) a.code: a};
  final balances = {
    for (final a in coa) a.code: a.bal + (opening[a.code] ?? 0),
  };

  for (final entry in entries.where((e) => e.status == JournalStatus.posted)) {
    for (final line in entry.lines) {
      final acct = normalByCode[line.ac];
      if (acct == null) {
        // A line referencing an account that is not in the chart of accounts
        // would silently drop one leg of the entry and unbalance the ledger.
        // Surface it loudly in debug rather than hiding the imbalance.
        assert(() {
          debugPrint(
            '[Accounting] WARNING: journal entry ${entry.id} references unknown '
            'account "${line.ac}"; this leg was dropped and the trial balance '
            'will not balance. Add the account to the chart of accounts.',
          );
          return true;
        }());
        continue;
      }
      final cur = balances[line.ac] ?? 0;
      balances[line.ac] = acct.isDebitNormal
          ? cur + line.dr - line.cr
          : cur + line.cr - line.dr;
    }
  }

  return [
    for (final a in coa)
      Account(
        code: a.code,
        name: a.name,
        type: a.type,
        sub: a.sub,
        normal: a.normal,
        bal: balances[a.code] ?? 0,
        contra: a.contra,
        note: a.note,
      ),
  ];
}

/// Retained Earnings: carries the profit made before the period.
const retainedEarningsCode = '3020';

/// Entries in [throughPeriodEnd] that are not in [period]: the ones dated
/// before the period starts.
///
/// Both lists come from the same repository with the same end date, so they
/// agree on every entry's date, and an entry whose date cannot be read (which
/// the repository lets through every range) is in both and so never counted
/// twice. Matching is by backend id; the human-readable number can repeat.
List<JournalEntry> entriesBeforePeriod({
  required List<JournalEntry> throughPeriodEnd,
  required List<JournalEntry> period,
}) {
  String key(JournalEntry e) => e.uuid ?? e.id;
  final inPeriod = {for (final e in period) key(e)};
  return [
    for (final e in throughPeriodEnd)
      if (!inPeriod.contains(key(e))) e,
  ];
}

/// Balances carried into a period from posted [priorEntries].
///
/// Asset, liability and equity accounts carry their own balance, so Cash on
/// Hand shows the money actually held, not just this period's movement.
/// Income and expense accounts start every period at zero; the profit they
/// made before it is carried in Retained Earnings, which keeps the trial
/// balance balanced.
Map<String, int> openingBalances(
  List<Account> coa,
  List<JournalEntry> priorEntries,
) {
  final byCode = {for (final a in coa) a.code: a};
  final opening = <String, int>{};
  var priorProfit = 0;

  for (final entry in priorEntries.where(
    (e) => e.status == JournalStatus.posted,
  )) {
    for (final line in entry.lines) {
      final acct = byCode[line.ac];
      // Unknown accounts are dropped here exactly as in [accountsWithBalances].
      if (acct == null) continue;
      switch (acct.type) {
        case AccountType.income:
        case AccountType.expense:
          priorProfit += line.cr - line.dr;
        case AccountType.asset:
        case AccountType.liability:
        case AccountType.equity:
          opening[acct.code] =
              (opening[acct.code] ?? 0) +
              (acct.isDebitNormal ? line.dr - line.cr : line.cr - line.dr);
      }
    }
  }

  if (priorProfit != 0) {
    if (byCode.containsKey(retainedEarningsCode)) {
      opening[retainedEarningsCode] =
          (opening[retainedEarningsCode] ?? 0) + priorProfit;
    } else {
      assert(() {
        debugPrint(
          '[Accounting] WARNING: no Retained Earnings account '
          '($retainedEarningsCode); profit before the period ($priorProfit) '
          'is not carried and the trial balance will not balance.',
        );
        return true;
      }());
    }
  }
  return opening;
}

/// The cash flow statement for posted [entries]: how much the money accounts
/// (cash, banks and wallets, see [isLiquidAccount]) changed, and why.
///
/// Every entry balances, so what moved the money is on its other lines: a
/// credit there brought money in, a debit took it out. Fixed assets are
/// investing; equity and long-term loans are financing, grouped by the same
/// [accounts] fields as the balance sheet. The rest is operating.
///
/// An entry that touches no money account (a credit sale, depreciation)
/// changes nothing here, and a transfer between two of them nets to zero.
/// Net change is read from the money accounts, so it always equals the
/// difference between their opening and closing balances.
({int operating, int investing, int financing, int netChange})
cashFlowFromJournal(List<JournalEntry> entries, List<Account> accounts) {
  final byCode = {for (final a in accounts) a.code: a};
  var netChange = 0;
  var investing = 0;
  var financing = 0;

  for (final entry in entries) {
    if (entry.status != JournalStatus.posted) continue;
    if (!entry.lines.any((l) => isLiquidAccount(l.ac))) continue;
    for (final line in entry.lines) {
      if (isLiquidAccount(line.ac)) {
        netChange += line.dr - line.cr;
        continue;
      }
      final account = byCode[line.ac];
      if (account == null) continue;
      if (account.type == AccountType.equity ||
          account.sub == 'Long-term liabilities') {
        financing += line.cr - line.dr;
      } else if (account.sub == 'Fixed assets') {
        investing += line.cr - line.dr;
      }
    }
  }

  return (
    operating: netChange - investing - financing,
    investing: investing,
    financing: financing,
    netChange: netChange,
  );
}
