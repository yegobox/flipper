import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, showFlipperMessage;
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/liquid_accounts.dart'
    show
        kBankAccountCode,
        kMobileMoneyAccountCode,
        liquidGroupOf,
        providerAccountFor;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/modules/accounting/data/accounting_balances.dart';
import 'package:flipper_web/modules/accounting/data/bank_rec_matching.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_balance_service.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/account_type_pill.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_icon.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_kpi_card.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_tag.dart';
import 'package:flipper_web/modules/accounting/widgets/money_accounts_breakdown.dart';
import 'package:flipper_web/modules/accounting/widgets/sms_balance_check_card.dart';
import 'package:flipper_web/modules/accounting/widgets/create_account_modal.dart';
import 'package:flipper_web/modules/accounting/widgets/lazy_row_scroller.dart';
import 'package:flipper_web/modules/accounting/widgets/status_pill.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

class AccountingGeneralLedgerView extends ConsumerStatefulWidget {
  const AccountingGeneralLedgerView({super.key});

  @override
  ConsumerState<AccountingGeneralLedgerView> createState() =>
      _AccountingGeneralLedgerViewState();
}

class _AccountingGeneralLedgerViewState
    extends ConsumerState<AccountingGeneralLedgerView> {
  final _scroll = ScrollController();
  final _highlightRowKey = GlobalKey();
  late final _scroller = LazyRowScroller(
    controller: _scroll,
    rowKey: _highlightRowKey,
    headerHeight: 260,
    firstGuessRowHeight: 46,
    // A scroll still in flight stops once another account is open: its row
    // index belongs to the account it was asked for.
    isAlive: () =>
        mounted && ref.read(ledgerAccountCodeProvider) == _scrollAccount,
  );

  /// Entry (`uuid ?? id`) whose postings are tinted (a search result for it).
  /// The entry number alone is not unique.
  String? _highlightKey;
  bool _scrollPending = false;

  /// Account whose ledger the pending scroll targets.
  String? _scrollAccount;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    // Search kept the ledger open: the request is already waiting.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _takeFocus(ref.read(accountingFocusProvider));
    });
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// Takes a journal-entry result only when the entry has a posting on the
  /// open account. Otherwise it is left for the Journal, which search opens.
  void _takeFocus(AccountingFocus? focus) {
    if (focus == null || focus.kind != AccountingSearchKind.journal) return;
    final entry = ref
        .read(accountingJournalProvider)
        .where((e) => (e.uuid ?? e.id) == focus.key)
        .firstOrNull;
    if (entry == null) return;
    final key = entry.uuid ?? entry.id;
    final posted = ref
        .read(generalLedgerPostingsProvider)
        .any((p) => _entryKey(p) == key);
    if (!posted) return;

    ref.read(accountingFocusProvider.notifier).state = null;
    _highlightTimer?.cancel();
    setState(() {
      _highlightKey = key;
      _scrollPending = true;
    });
    _highlightTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _highlightKey = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AccountingFocus?>(accountingFocusProvider, (_, next) {
      _takeFocus(next);
    });
    final l10n = context.flipperL10n;
    final code = ref.watch(ledgerAccountCodeProvider);
    final accounts = ref.watch(accountingAccountsProvider);
    final currency = ref.watch(accountingCurrencyProvider);
    final accountMap = {for (final a in accounts) a.code: a};
    final account = accountMap[code];
    final postings = ref.watch(generalLedgerPostingsProvider);

    final highlightKey = _highlightKey;
    final firstHighlighted = highlightKey == null
        ? -1
        : postings.indexWhere((p) => _entryKey(p) == highlightKey);
    if (_scrollPending) {
      _scrollPending = false;
      _scrollAccount = code;
      if (firstHighlighted >= 0) _scroller.scrollTo(firstHighlighted);
    }

    // A busy till's Cash on Hand has thousands of postings: build only the
    // rows on screen.
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AccountingPageHeader(
                      eyebrow: l10n.booksDaybook,
                      title: l10n.booksGeneralLedger,
                      subtitle: l10n.booksAccountPostingHistory(currency),
                      actions: [
                        DropdownButton<String>(
                          value: code,
                          items: [
                            for (final a in accounts)
                              DropdownMenuItem(
                                value: a.code,
                                child: Text('${a.code} · ${a.name}'),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) {
                              ref
                                      .read(ledgerAccountCodeProvider.notifier)
                                      .state =
                                  v;
                            }
                          },
                        ),
                      ],
                    ),
                    if (account != null)
                      AccountingCard(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          children: [
                            Text(
                              account.code,
                              style: AccountingTokens.mono(
                                fontSize: 14,
                                color: AccountingTokens.ink3,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                account.name,
                                style: AccountingTokens.sans(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 12),
                            AccountTypePill(type: account.type),
                            const SizedBox(width: 12),
                            Text(
                              l10n.booksClosingBalance(money(account.bal)),
                              style: AccountingTokens.mono(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
              if (postings.isEmpty)
                const SliverToBoxAdapter(
                  child: AccountingCard(child: Column(children: [])),
                )
              else
                SliverAccountingCard(
                  sliver: SliverList.builder(
                    itemCount: postings.length,
                    itemBuilder: (context, i) {
                      _scroller.lastBuilt = i;
                      return _GlPostingRow(
                        key: i == firstHighlighted ? _highlightRowKey : null,
                        posting: postings[i],
                        highlight: _entryKey(postings[i]) == highlightKey,
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The identity search gives an entry: its uuid, else its number.
String _entryKey(GlPosting p) => p.jeUuid ?? p.jeId;

class _GlPostingRow extends StatelessWidget {
  const _GlPostingRow({
    super.key,
    required this.posting,
    this.highlight = false,
  });

  final GlPosting posting;

  /// Tinted while a search result is pointing at this posting's entry.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = posting;
    return Container(
      color: highlight ? AccountingTokens.accentTint : null,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              p.date,
              style: AccountingTokens.sans(
                fontSize: 13,
                color: AccountingTokens.ink3,
              ),
            ),
          ),
          Expanded(
            child: Text(p.memo, style: AccountingTokens.sans(fontSize: 13.5)),
          ),
          SizedBox(
            width: 90,
            child: Text(
              p.debit > 0 ? money(p.debit) : '—',
              style: AccountingTokens.mono(
                fontSize: 13,
                color: AccountingTokens.drInk,
              ),
              textAlign: TextAlign.right,
            ),
          ),
          SizedBox(
            width: 90,
            child: Text(
              p.credit > 0 ? money(p.credit) : '—',
              style: AccountingTokens.mono(
                fontSize: 13,
                color: AccountingTokens.crInk,
              ),
              textAlign: TextAlign.right,
            ),
          ),
          SizedBox(
            width: 100,
            child: Text(
              money(p.balance),
              style: AccountingTokens.mono(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}

/// Stable id per statement line so re-imports and match updates upsert the
/// same row on both backends (valid UUID for Postgres, plain doc id for Ditto).
///
/// A statement can hold the same line twice (two equal fees in a day):
/// [repeat] counts the equal lines before this one. The first keeps the plain
/// id, which lines imported before repeats were counted already have.
String _bankLineId(
  String businessId, {
  required String date,
  required int amt,
  required String desc,
  int repeat = 0,
}) => const Uuid().v5(
  Namespace.url.value,
  'flipper:bank-line:$businessId:$date:$amt:$desc'
  '${repeat == 0 ? '' : ':repeat-$repeat'}',
);

/// The id to update an existing line under: its stored id when it has one
/// (an SMS Bridge line's id is not derivable), else the import scheme.
String _bankLineDocId(String businessId, BankLine line) =>
    line.id ??
    _bankLineId(businessId, date: line.date, amt: line.amt, desc: line.desc);

String _bankLineDateLabel(String? isoDate) {
  final dt = isoDate == null ? null : DateTime.tryParse(isoDate);
  if (dt == null) return isoDate ?? '';
  const months = [
    '',
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[dt.month]} ${dt.day}';
}

/// Debug-only: wipe imported statement lines + in-memory meta so you can re-import.
Future<void> _clearBankStatementImport(
  BuildContext context,
  WidgetRef ref,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Clear bank import?'),
      content: const Text(
        'Deletes all imported statement lines for this business and resets '
        'match state. Journal entries are not affected.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Clear'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  final businessId = ref.read(accountingBusinessIdProvider);
  if (businessId.isNotEmpty) {
    await ref
        .read(accountingLedgerRepositoryProvider)
        .clearBankStatementLines(businessId: businessId);
  }

  ref.read(bankRecLocalLinesProvider.notifier).state = const [];
  ref.read(bankStatementMetaProvider.notifier).state = null;
  ref.read(bankRecFinishedProvider.notifier).state = false;

  if (!context.mounted) return;
  showFlipperMessage(
    context,
    'Bank import cleared',
    detail: 'You can import a statement again',
    tone: FlipperMessageTone.success,
  );
}

Future<void> _importBankStatement(BuildContext context, WidgetRef ref) async {
  // Reading a statement takes a while, and the page stays usable: its lines
  // belong to the account and business open when Import was tapped.
  final businessId = ref.read(accountingBusinessIdProvider);
  final accountCode = ref.read(bankRecAccountCodeProvider);
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['pdf'],
    withData: true,
  );
  final file = picked?.files.single;
  final bytes = file?.bytes;
  if (file == null || bytes == null) return;

  if (!context.mounted) return;
  showFlipperMessage(
    context,
    context.flipperL10n.booksReadingStatement,
    detail: file.name,
    icon: Icons.sync,
  );

  try {
    final statement = await ref.read(bankStatementServiceProvider).parse(bytes);
    final repo = ref.read(accountingLedgerRepositoryProvider);

    // Lines the SMS Bridge already added for the same day and amount stand
    // in for the statement's copy, so the money is not on the feed twice.
    final smsLines = <String, List<BankLine>>{};
    if (businessId.isNotEmpty) {
      final accountLines = await repo
          .watchBankLines(businessId: businessId, bankAccountCode: accountCode)
          .first;
      for (final l in accountLines) {
        if (l.isFromSms && l.isoDate != null) {
          smsLines.putIfAbsent('${l.isoDate}|${l.amt}', () => []).add(l);
        }
      }
    }

    final lines = <BankLine>[];
    final repeats = <(String, int, String), int>{};
    for (final parsed in statement.lines) {
      final iso = DateTime.tryParse(parsed.date ?? '');
      final isoDate = iso?.toIso8601String().substring(0, 10);
      final amt = parsed.amount.round();
      final sameSms = smsLines['$isoDate|$amt'];
      if (sameSms != null && sameSms.isNotEmpty) {
        lines.add(sameSms.removeAt(0));
        continue;
      }
      final date = _bankLineDateLabel(parsed.date);
      final desc = parsed.description ?? '';
      final repeat = repeats[(date, amt, desc)] ?? 0;
      repeats[(date, amt, desc)] = repeat + 1;
      final line = BankLine(
        id: _bankLineId(
          businessId,
          date: date,
          amt: amt,
          desc: desc,
          repeat: repeat,
        ),
        date: date,
        desc: desc,
        amt: amt,
        matched: false,
        isoDate: isoDate,
      );
      lines.add(line);
      if (businessId.isNotEmpty) {
        await repo.upsertBankLine(
          businessId: businessId,
          line: line,
          id: line.id,
          bankAccountCode: accountCode,
        );
      }
    }

    if (ref.read(accountingBusinessIdProvider) == businessId &&
        ref.read(bankRecAccountCodeProvider) == accountCode) {
      ref.read(bankRecLocalLinesProvider.notifier).state = lines;
      ref.read(bankStatementMetaProvider.notifier).state = statement;
      ref.read(bankRecFinishedProvider.notifier).state = false;
    }

    if (!context.mounted) return;
    showFlipperMessage(
      context,
      context.flipperL10n.booksStatementImported,
      detail: context.flipperL10n.booksStatementLinesLoaded(
        lines.length,
        statement.bankName ?? file.name,
      ),
      tone: FlipperMessageTone.success,
    );
  } catch (e) {
    if (!context.mounted) return;
    showFlipperMessage(
      context,
      context.flipperL10n.booksImportFailed,
      detail: '$e',
      tone: FlipperMessageTone.error,
    );
  }
}

Future<List<JournalEntry>> _journalEntriesForBankRec(WidgetRef ref) async {
  final businessId = ref.read(accountingBusinessIdProvider);
  if (businessId.isEmpty) return [];
  final repo = ref.read(accountingLedgerRepositoryProvider);
  final meta = ref.read(bankStatementMetaProvider);
  final (start, end) = bankRecJournalDateRange(meta);
  final scoped = await repo
      .watchJournalEntries(
        businessId: businessId,
        startDate: start,
        endDate: end,
      )
      .first;
  // If the statement period was wrong or sparse, search the full ledger too.
  if (scoped.length >= 25) return scoped;
  final all = await repo.watchJournalEntries(businessId: businessId).first;
  if (all.length <= scoped.length) return scoped;
  final seen = <String>{};
  return [
    for (final e in [...scoped, ...all])
      if (seen.add(e.uuid ?? e.id)) e,
  ];
}

/// The account's lines as stored: a fresh import shows its lines unmatched.
/// Falls back to the lines on screen when they cannot be read in time, so the
/// match goes on without them. Never fails.
Future<List<BankLine>> _storedBankLines(
  WidgetRef ref, {
  required String businessId,
  required String bankAccountCode,
}) async {
  final onScreen = ref.read(accountingBankLinesProvider);
  if (businessId.isEmpty) return onScreen;
  try {
    return await ref
        .read(accountingLedgerRepositoryProvider)
        .watchBankLines(
          businessId: businessId,
          bankAccountCode: bankAccountCode,
        )
        .first
        .timeout(const Duration(seconds: 5));
  } catch (_) {
    return onScreen;
  }
}

Future<void> _matchBankLine(
  BuildContext context,
  WidgetRef ref,
  BankLine line,
) async {
  // The page stays usable while the journal loads and the match is written, so
  // the match keeps to the account and business the line was tapped in.
  final bankAccountCode = ref.read(bankRecAccountCodeProvider);
  final businessId = ref.read(accountingBusinessIdProvider);
  final lineId = _bankLineDocId(businessId, line);
  final stored = _storedBankLines(
    ref,
    businessId: businessId,
    bankAccountCode: bankAccountCode,
  );
  final journal = await _journalEntriesForBankRec(ref);
  final storedLines = await stored;
  final matchCandidates = findBankMatchCandidates(
    journal: journal,
    line: line,
    primaryAccountCode: bankAccountCode,
    otherLines: storedLines.where(
      (l) => _bankLineDocId(businessId, l) != lineId,
    ),
  );
  if (!context.mounted) return;

  if (matchCandidates.isEmpty) {
    // No existing journal moves this amount (bank fees, transfers, owner
    // draws, un-rung income, …). Instead of a dead end, let the user pick a
    // plain-language category; we post the balanced entry for them and match.
    await _categorizeBankLine(
      context,
      ref,
      line,
      businessId: businessId,
      bank: bankAccountCode,
    );
    return;
  }

  BankMatchCandidate? chosen = matchCandidates.length == 1
      ? matchCandidates.first
      : await _pickBankMatchCandidate(context, matchCandidates, line);
  if (chosen == null || !context.mounted) return;

  if (chosen.accountCode != bankAccountCode) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.flipperL10n.booksMatchDifferentAccountTitle),
        content: Text(
          context.flipperL10n.booksMatchDifferentAccountBody(
            money(line.amt.abs()),
            liquidAccountLabel(chosen.accountCode),
            chosen.accountCode,
            liquidAccountLabel(bankAccountCode),
            bankAccountCode,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.flipperL10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.flipperL10n.booksMatch),
          ),
        ],
      ),
    );
    if (ok != true) return;
  }

  final entry = chosen.entry;
  await _persistBankLineMatch(
    ref,
    line,
    businessId: businessId,
    bankAccountCode: bankAccountCode,
    entryUuid: entry.uuid ?? entry.id,
    entryNumber: entry.id,
  );

  if (!context.mounted) return;
  showFlipperMessage(
    context,
    context.flipperL10n.booksBankLineMatched,
    detail: '${line.desc} → ${entry.id}',
    tone: FlipperMessageTone.success,
  );
}

/// Marks [line] matched in local state + persists the link to the ledger
/// backend. Shared by auto-match and the categorize-and-create flow.
Future<void> _persistBankLineMatch(
  WidgetRef ref,
  BankLine line, {
  required String businessId,
  required String bankAccountCode,
  required String entryUuid,
  required String entryNumber,
}) async {
  final matched = line.copyWith(matched: true, je: entryNumber);

  // The line is no longer on screen when another account or business was opened
  // meanwhile: the lines shown now stay as they are.
  final lines = List<BankLine>.from(ref.read(accountingBankLinesProvider));
  // Equal lines of one statement share an id, so the tapped one goes first.
  var index = lines.indexOf(line);
  if (index < 0 && line.id != null) {
    index = lines.indexWhere((l) => l.id == line.id);
  }
  if (index >= 0) {
    lines[index] = matched;
    ref.read(bankRecLocalLinesProvider.notifier).state = lines;
    ref.read(bankRecFinishedProvider.notifier).state = false;
  }

  if (businessId.isNotEmpty) {
    await ref
        .read(accountingLedgerRepositoryProvider)
        .upsertBankLine(
          businessId: businessId,
          line: matched,
          id: _bankLineDocId(businessId, line),
          bankAccountCode: bankAccountCode,
          matchedJournalEntryId: entryUuid,
          matchedEntryNumber: entryNumber,
        );
  }
}

/// A plain-language reason a bank line exists, mapped to the GL account the
/// non-bank leg of the auto-generated journal entry should hit.
class _BankLineCategory {
  const _BankLineCategory({
    required this.label,
    required this.hint,
    required this.accountCode,
  });

  final String label;
  final String hint;

  /// GL code for the counter-leg (the other leg is the reconciled account).
  final String accountCode;
}

/// Categories shown when no journal matches a bank line. Money-in and money-out
/// lists differ; every code exists in the default chart of accounts. [account]
/// is the reconciled one: money can't be moved from it to itself, and the
/// ledger keeps one line per account of an entry.
List<_BankLineCategory> _bankLineCategories(
  FlipperAppLocalizations l10n, {
  required bool moneyIn,
  required String account,
}) {
  final isWallet = liquidGroupOf(account) == kMobileMoneyAccountCode;
  if (moneyIn) {
    return [
      _BankLineCategory(
        label: l10n.booksBankCatSaleIncome,
        hint: l10n.booksBankCatSaleIncomeHint,
        accountCode: '4010',
      ),
      _BankLineCategory(
        label: l10n.booksBankCatCustomerPaid,
        hint: l10n.booksBankCatCustomerPaidHint,
        accountCode: '1100',
      ),
      _BankLineCategory(
        label: l10n.booksBankCatOwnerAdded,
        hint: l10n.booksBankCatOwnerAddedHint,
        accountCode: '3010',
      ),
      _BankLineCategory(
        label: l10n.booksBankCatLoanReceived,
        hint: l10n.booksBankCatLoanReceivedHint,
        accountCode: '2200',
      ),
      _BankLineCategory(
        label: l10n.booksBankCatFromCash,
        hint: l10n.booksBankCatFromCashHint,
        accountCode: '1010',
      ),
      if (isWallet)
        _BankLineCategory(
          label: l10n.booksBankCatFromBank,
          hint: l10n.booksBankCatFromBankHint,
          accountCode: kBankAccountCode,
        ),
      if (account != kMobileMoneyAccountCode)
        _BankLineCategory(
          label: l10n.booksBankCatFromMomo,
          hint: l10n.booksBankCatFromMomoHint,
          accountCode: kMobileMoneyAccountCode,
        ),
      _BankLineCategory(
        label: l10n.booksBankCatOtherIncome,
        hint: l10n.booksBankCatOtherIncomeHint,
        accountCode: '4020',
      ),
    ];
  }
  return [
    _BankLineCategory(
      label: l10n.booksBankCatBankFee,
      hint: l10n.booksBankCatBankFeeHint,
      accountCode: '6000',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatPaidSupplier,
      hint: l10n.booksBankCatPaidSupplierHint,
      accountCode: '1200',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatRent,
      hint: l10n.booksBankCatRentHint,
      accountCode: '6010',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatSalaries,
      hint: l10n.booksBankCatSalariesHint,
      accountCode: '6020',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatUtilities,
      hint: l10n.booksBankCatUtilitiesHint,
      accountCode: '6030',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatTransport,
      hint: l10n.booksBankCatTransportHint,
      accountCode: '6040',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatLoanRepayment,
      hint: l10n.booksBankCatLoanRepaymentHint,
      accountCode: '2200',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatOwnerWithdrew,
      hint: l10n.booksBankCatOwnerWithdrewHint,
      accountCode: '3010',
    ),
    _BankLineCategory(
      label: l10n.booksBankCatToCash,
      hint: l10n.booksBankCatToCashHint,
      accountCode: '1010',
    ),
    if (isWallet)
      _BankLineCategory(
        label: l10n.booksBankCatToBank,
        hint: l10n.booksBankCatToBankHint,
        accountCode: kBankAccountCode,
      ),
    if (account != kMobileMoneyAccountCode)
      _BankLineCategory(
        label: l10n.booksBankCatToMomo,
        hint: l10n.booksBankCatToMomoHint,
        accountCode: kMobileMoneyAccountCode,
      ),
    _BankLineCategory(
      label: l10n.booksBankCatOtherExpense,
      hint: l10n.booksBankCatOtherExpenseHint,
      accountCode: '6000',
    ),
  ];
}

/// Balanced double-entry for a bank line categorized as [categoryCode].
/// Money in → Dr Bank / Cr category; money out → Dr category / Cr Bank.
List<JournalLine> _bankAdjustmentLines(
  BankLine line,
  String categoryCode, {
  required String bank,
}) {
  final amt = line.amt.abs();
  if (line.amt >= 0) {
    return [
      JournalLine(ac: bank, dr: amt),
      JournalLine(ac: categoryCode, cr: amt),
    ];
  }
  return [
    JournalLine(ac: categoryCode, dr: amt),
    JournalLine(ac: bank, cr: amt),
  ];
}

/// Lets the user categorize an unmatched bank line in plain language, then
/// posts the balanced journal entry for them and matches the line — no
/// accounting knowledge required.
Future<void> _categorizeBankLine(
  BuildContext context,
  WidgetRef ref,
  BankLine line, {
  required String businessId,
  required String bank,
}) async {
  final moneyIn = line.amt >= 0;
  final categoryIndex = await showDialog<int>(
    context: context,
    builder: (context) => _BankLineCategoryDialog(line: line, account: bank),
  );
  if (categoryIndex == null || !context.mounted) return;
  final category = _bankLineCategories(
    context.flipperL10n,
    moneyIn: moneyIn,
    account: bank,
  )[categoryIndex];
  // The memo is persisted ledger data shared by every user of the business,
  // so it is always written in English regardless of the UI language.
  final memoLabel = _bankLineCategories(
    lookupFlipperAppLocalizations(const Locale('en')),
    moneyIn: moneyIn,
    account: bank,
  )[categoryIndex].label;

  if (businessId.isEmpty) return;

  // Derive everything from the stable bank-line id so a retry after a partial
  // failure converges on the same documents instead of double-counting: the
  // header is upserted under a deterministic id, the ref is collision-free, and
  // the bank-line match is keyed identically.
  final bankLineId = _bankLineDocId(businessId, line);
  final deterministicEntryId = 'je_bankrec_$bankLineId';
  final refText =
      'ADJ-${bankLineId.replaceAll('-', '').substring(0, 10).toUpperCase()}';
  final entry = JournalEntry(
    id: refText,
    date: bankLineEntryDate(line, DateTime.now()),
    memo: '$memoLabel · ${line.desc}',
    ref: refText,
    status: JournalStatus.posted,
    src: 'Bank rec',
    lines: _bankAdjustmentLines(line, category.accountCode, bank: bank),
  );

  try {
    final ledger = ref.read(accountingLedgerRepositoryProvider);
    final entryId = await ledger.batchWrites(
      businessId: businessId,
      perfLabel: 'books.save_bank_rec',
      writes: () async {
        final entryId = await ledger.createJournalEntry(
          businessId: businessId,
          entry: entry,
          journalCode: 'misc',
          entryId: deterministicEntryId,
        );
        // createJournalEntry writes the header with the entry's status, but
        // post explicitly so the entry counts in balances/reports regardless
        // of backend. Both create and post are idempotent upserts on the
        // deterministic id, so a retry re-runs the whole sequence without
        // producing duplicates.
        await ledger.postJournalEntry(businessId: businessId, entryId: entryId);
        return entryId;
      },
    );
    _refreshJournalUnlessLive(ref);

    await _persistBankLineMatch(
      ref,
      line,
      businessId: businessId,
      bankAccountCode: bank,
      entryUuid: entryId,
      entryNumber: refText,
    );

    if (!context.mounted) return;
    showFlipperMessage(
      context,
      context.flipperL10n.booksEntryCreatedMatched,
      detail: context.flipperL10n.booksEntryCreatedMatchedDetail(
        category.label,
        money(line.amt.abs()),
        liquidAccountLabel(bank),
        refText,
      ),
      tone: FlipperMessageTone.success,
    );
  } catch (e) {
    if (!context.mounted) return;
    _showEntryNotCreated(context, e);
  }
}

/// Closes the gap between the bank's SMS balance and Books with one entry,
/// categorized in plain language like an unmatched bank line. Keyed on the
/// account and the balance's time, so a retry converges on the same entry.
Future<void> _postSmsBalanceAdjustment(
  BuildContext context,
  WidgetRef ref,
  int amount,
  SmsBalanceTotal total,
) async {
  final businessId = ref.read(accountingBusinessIdProvider);
  final bank = ref.read(bankRecAccountCodeProvider);
  final line = BankLine(
    date: DateFormat('MMM d', 'en_US').format(total.observedAt),
    // Ledger data shared by every user: English, like the category memo.
    desc: 'Balance per bank SMS',
    amt: amount,
    matched: false,
  );
  final categoryIndex = await showDialog<int>(
    context: context,
    builder: (context) => _BankLineCategoryDialog(line: line, account: bank),
  );
  if (categoryIndex == null || !context.mounted) return;
  final category = _bankLineCategories(
    context.flipperL10n,
    moneyIn: amount >= 0,
    account: bank,
  )[categoryIndex];
  final memoLabel = _bankLineCategories(
    lookupFlipperAppLocalizations(const Locale('en')),
    moneyIn: amount >= 0,
    account: bank,
  )[categoryIndex].label;

  if (businessId.isEmpty) return;
  final stamp = total.observedAt.toUtc().millisecondsSinceEpoch;
  final refText = 'BAL-$bank-$stamp';
  final entry = JournalEntry(
    id: refText,
    date: DateFormat('yyyy-MM-dd', 'en_US').format(total.observedAt),
    memo: '$memoLabel · ${line.desc}',
    ref: refText,
    status: JournalStatus.posted,
    src: 'Bank rec',
    lines: _bankAdjustmentLines(line, category.accountCode, bank: bank),
  );
  try {
    final ledger = ref.read(accountingLedgerRepositoryProvider);
    await ledger.batchWrites(
      businessId: businessId,
      perfLabel: 'books.save_bank_rec',
      writes: () async {
        final entryId = await ledger.createJournalEntry(
          businessId: businessId,
          entry: entry,
          journalCode: 'misc',
          entryId: 'je_bankrec_bal_${bank}_$stamp',
        );
        await ledger.postJournalEntry(businessId: businessId, entryId: entryId);
      },
    );
    _refreshJournalUnlessLive(ref);
    if (!context.mounted) return;
    showFlipperMessage(
      context,
      context.flipperL10n.booksEntryCreatedMatched,
      detail: context.flipperL10n.booksEntryCreatedMatchedDetail(
        category.label,
        money(amount.abs()),
        liquidAccountLabel(bank),
        refText,
      ),
      tone: FlipperMessageTone.success,
    );
  } catch (e) {
    if (!context.mounted) return;
    _showEntryNotCreated(context, e);
  }
}

void _showEntryNotCreated(BuildContext context, Object error) {
  final l10n = context.flipperL10n;
  showFlipperMessage(
    context,
    l10n.booksCouldNotCreateEntry,
    detail: error is ClosedPeriodException
        ? l10n.booksMonthIsClosed(error.month)
        : '$error',
    tone: FlipperMessageTone.error,
  );
}

Future<void> _saveSmsBalanceAlert(
  BuildContext context,
  WidgetRef ref,
  String bankAccountCode,
  int threshold,
) async {
  final l10n = context.flipperL10n;
  try {
    await ref
        .read(bankBalanceServiceProvider)
        .setAlert(bankAccountCode: bankAccountCode, threshold: threshold);
    ref.invalidate(smsBalanceAlertsProvider);
    if (!context.mounted) return;
    showFlipperMessage(
      context,
      l10n.booksSmsBalanceAlertSaved,
      tone: FlipperMessageTone.success,
    );
  } catch (e) {
    if (!context.mounted) return;
    showFlipperMessage(
      context,
      l10n.booksSmsBalanceAlertFailed,
      detail: '$e',
      tone: FlipperMessageTone.error,
    );
  }
}

class _BankLineCategoryDialog extends StatelessWidget {
  const _BankLineCategoryDialog({required this.line, required this.account});

  final BankLine line;
  final String account;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final moneyIn = line.amt >= 0;
    final categories = _bankLineCategories(
      l10n,
      moneyIn: moneyIn,
      account: account,
    );
    return AlertDialog(
      title: Text(
        moneyIn ? l10n.booksWhereMoneyFrom : l10n.booksWhatPaymentFor,
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AccountingTokens.surface2,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${line.date} · ${line.desc}',
                      style: AccountingTokens.sans(
                        fontSize: 13,
                        color: AccountingTokens.ink2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    line.amt < 0 ? '(${money(-line.amt)})' : money(line.amt),
                    style: AccountingTokens.mono(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: moneyIn
                          ? AccountingTokens.gainInk
                          : AccountingTokens.lossInk,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.booksPickClosestMatch,
              style: AccountingTokens.sans(
                fontSize: 12,
                color: AccountingTokens.ink3,
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (i, c) in categories.indexed)
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        title: Text(
                          c.label,
                          style: AccountingTokens.sans(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          c.hint,
                          style: AccountingTokens.sans(
                            fontSize: 12,
                            color: AccountingTokens.ink3,
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: () => Navigator.of(context).pop(i),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

Future<BankMatchCandidate?> _pickBankMatchCandidate(
  BuildContext context,
  List<BankMatchCandidate> candidates,
  BankLine line,
) {
  return showDialog<BankMatchCandidate>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.flipperL10n.booksMatchBankLine),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${line.date} · ${line.desc}',
              style: AccountingTokens.sans(
                fontSize: 13,
                color: AccountingTokens.ink3,
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final c in candidates)
                    ListTile(
                      dense: true,
                      title: Text(
                        '${c.entry.id} · ${c.entry.date}',
                        style: AccountingTokens.mono(fontSize: 13),
                      ),
                      subtitle: Text(
                        '${c.entry.memo} · ${liquidAccountLabel(c.accountCode)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(context).pop(c),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.flipperL10n.cancel),
        ),
      ],
    ),
  );
}

class AccountingBankRecView extends ConsumerWidget {
  const AccountingBankRecView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final lines = ref.watch(accountingBankLinesProvider);
    final accounts = ref.watch(accountingAccountsProvider);
    final currency = ref.watch(accountingCurrencyProvider);
    final period = ref.watch(accountingPeriodLabelProvider);
    final finished = ref.watch(bankRecFinishedProvider);
    final meta = ref.watch(bankStatementMetaProvider);
    final accountCode = ref.watch(bankRecAccountCodeProvider);
    final bankBal = accounts
        .where((a) => a.code == accountCode)
        .fold<int>(0, (s, a) => s + a.bal);
    // Owner/Admin only: null for anyone else, and the check stays hidden.
    final smsBalances = ref.watch(smsBankBalancesProvider).value;
    final smsTotal = smsBalances?.totalForAccount(accountCode);
    // Prefer the imported statement's closing balance, then the balance the
    // bank last stated by SMS; fall back to the GL.
    // The footnote below keys off the same value, so it names the real source.
    final importedClosing = meta?.closingBalance?.round();
    final statementBalance = importedClosing ?? smsTotal?.balance ?? bankBal;
    // Fall back to the picked account's name in the chart of accounts, then to
    // what the app calls it.
    final bankAccounts = accounts.where((a) => a.code == accountCode);
    final bankAccountName = bankAccounts.isNotEmpty
        ? bankAccounts.first.name
        : '';
    final bankName =
        meta?.bankName ??
        (bankAccountName.isNotEmpty
            ? bankAccountName
            : liquidAccountLabel(accountCode));
    final matched = lines.where((l) => l.matched).length;
    final unmatched = lines.length - matched;
    final diff = lines
        .where((l) => !l.matched)
        .fold<int>(0, (s, l) => s + l.amt);
    final canFinish = unmatched == 0 && lines.isNotEmpty && !finished;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: l10n.booksDaybook,
            title: l10n.booksBankReconciliation,
            subtitle: l10n.booksBankRecSubtitle(bankName, currency, period),
            actions: [
              if (kDebugMode)
                AccountingButton(
                  label: 'Clear import',
                  icon: Icons.delete_outline,
                  small: true,
                  onPressed: () => _clearBankStatementImport(context, ref),
                ),
              AccountingButton(
                label: l10n.booksImportStatement,
                icon: Icons.sync,
                small: true,
                onPressed: () => _importBankStatement(context, ref),
              ),
              AccountingButton(
                label: finished
                    ? l10n.booksReconciled
                    : l10n.booksFinishReconciliation,
                icon: Icons.check,
                primary: true,
                small: true,
                enabled: canFinish || finished,
                onPressed: canFinish
                    ? () {
                        ref.read(bankRecFinishedProvider.notifier).state = true;
                        showFlipperMessage(
                          context,
                          l10n.booksReconciliationComplete,
                          detail: l10n.booksLinesMatchedOfTotal(
                            '${lines.length}',
                            '${lines.length}',
                          ),
                          tone: FlipperMessageTone.success,
                        );
                      }
                    : null,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: SegmentedButton<String>(
              key: const Key('bank_rec_account'),
              segments: [
                for (final code in reconcilableAccountCodes(accounts))
                  ButtonSegment(
                    value: code,
                    label: Text(switch (code) {
                      kBankAccountCode => l10n.booksBankRecAccountBank,
                      kMobileMoneyAccountCode => l10n.booksBankRecAccountMomo,
                      _ => liquidAccountLabel(code),
                    }),
                  ),
              ],
              selected: {accountCode},
              onSelectionChanged: (picked) {
                // Local lines belong to the account they were imported for.
                ref.read(bankRecLocalLinesProvider.notifier).state = null;
                ref.read(bankStatementMetaProvider.notifier).state = null;
                ref.read(bankRecFinishedProvider.notifier).state = false;
                ref.read(bankRecAccountCodeProvider.notifier).state =
                    picked.first;
              },
            ),
          ),
          AccountingKpiGrid(
            maxColumns: 3,
            children: [
              AccountingKpiCard(
                label: l10n.booksStatementBalance,
                value: statementBalance,
                icon: AccIcon.wallet,
                tone: KpiTone.blue,
                footnote: importedClosing != null
                    ? l10n.booksFromImportedStatement
                    : smsTotal != null
                    ? l10n.booksFromBankSms(smsBalanceTime(smsTotal.observedAt))
                    : null,
              ),
              AccountingKpiCard(
                label: l10n.booksMatched,
                value: matched,
                icon: AccIcon.check,
                tone: KpiTone.green,
                footnote: lines.isEmpty
                    ? l10n.booksNoLinesYet
                    : l10n.booksOfTotal('${lines.length}'),
                currencyPrefix: false,
              ),
              AccountingKpiCard(
                label: l10n.booksNeedsAttention,
                value: unmatched,
                icon: AccIcon.warn,
                tone: KpiTone.amber,
                footnote: money(diff.abs()),
              ),
            ],
          ),
          if (smsTotal != null) ...[
            const SizedBox(height: 16),
            Builder(
              builder: (context) {
                final alert = ref
                    .watch(smsBalanceAlertsProvider)
                    .value?[accountCode];
                return SmsBalanceCheckCard(
                  // Rebuilt when the saved level arrives, so the field shows it.
                  key: ValueKey('sms-balance-$accountCode-${alert?.threshold}'),
                  total: smsTotal,
                  accounts: smsBalances!.accountsForAccount(accountCode),
                  gaps: smsBalances.gapsForAccount(accountCode),
                  check: SmsBalanceCheck(
                    bank: smsTotal.balance,
                    books: bankBal,
                    lines: lines,
                    asOf: smsTotal.observedAt,
                  ),
                  alert: alert,
                  onPostAdjustment: (amount) =>
                      _postSmsBalanceAdjustment(context, ref, amount, smsTotal),
                  onSaveAlert: providerAccountFor(accountCode) != null
                      ? null
                      : (threshold) => _saveSmsBalanceAlert(
                          context,
                          ref,
                          accountCode,
                          threshold,
                        ),
                );
              },
            ),
          ],
          const SizedBox(height: 16),
          AccountingCard(
            child: Column(
              children: [
                AccountingCardHeader(
                  title: l10n.booksStatementLines,
                  subtitle: l10n.booksMatchEachLine,
                ),
                if (lines.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.booksNoStatementLines,
                      style: AccountingTokens.sans(
                        fontSize: 13.5,
                        color: AccountingTokens.ink3,
                      ),
                    ),
                  ),
                for (var i = 0; i < lines.length; i++)
                  Builder(
                    builder: (context) {
                      final l = lines[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 70,
                              child: Text(
                                l.date,
                                style: AccountingTokens.sans(
                                  fontSize: 13,
                                  color: AccountingTokens.ink3,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                l.desc,
                                style: AccountingTokens.sans(fontSize: 13.5),
                              ),
                            ),
                            Text(
                              l.amt < 0 ? '(${money(-l.amt)})' : money(l.amt),
                              style: AccountingTokens.mono(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: l.amt < 0
                                    ? AccountingTokens.lossInk
                                    : AccountingTokens.gainInk,
                              ),
                            ),
                            const SizedBox(width: 16),
                            if (l.matched) ...[
                              Text(
                                l.je ?? '—',
                                style: AccountingTokens.mono(
                                  fontSize: 12,
                                  color: AccountingTokens.accent,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const MatchedPill(),
                            ] else
                              AccountingButton(
                                label: l10n.booksMatch,
                                primary: true,
                                small: true,
                                onPressed: () =>
                                    _matchBankLine(context, ref, l),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class AccountingTaxVatView extends ConsumerWidget {
  const AccountingTaxVatView({super.key});

  static const _netVatGradient = LinearGradient(
    begin: Alignment(-0.5, -0.8),
    end: Alignment(0.8, 1),
    colors: [Color(0xFFFFFBF2), Color(0xFFFEF3E2)],
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final vat = ref.watch(accountingVatProvider);
    final period = ref.watch(accountingPeriodLabelProvider);
    final ratePct = vat != null ? (vat.rate * 100).round() : 18;
    final outputVat = vat?.outputVat ?? 0;
    final inputVat = vat?.inputVat ?? 0;
    final netPayable = vat?.netPayable ?? 0;
    final totalSales = vat?.totalSalesVatInclusive ?? 0;
    final dueDate = vat?.dueDate ?? '—';

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: l10n.booksCompliance,
            title: l10n.booksTaxVat,
            subtitle: l10n.booksVatSubtitle('$ratePct', period),
          ),
          AccountingKpiGrid(
            maxColumns: 3,
            children: [
              AccountingKpiCard(
                label: l10n.booksOutputVatOnSales,
                value: outputVat,
                icon: AccIcon.arrowUpRight,
                tone: KpiTone.green,
              ),
              AccountingKpiCard(
                label: l10n.booksInputVatReclaimable,
                value: inputVat,
                icon: AccIcon.arrowDown,
                tone: KpiTone.blue,
              ),
              AccountingKpiCard(
                label: l10n.booksNetVatPayable,
                value: netPayable,
                icon: AccIcon.receipt,
                tone: KpiTone.amber,
                note: vat != null ? l10n.booksDueDate(dueDate) : null,
                highlightGradient: _netVatGradient,
              ),
            ],
          ),
          const SizedBox(height: 16),
          AccountingCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                  child: Row(
                    children: [
                      Text(
                        l10n.booksVatReturnSummary,
                        style: AccountingTokens.cardTitle,
                      ),
                      const Spacer(),
                      AccountingTag(label: l10n.booksDraft),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
                  child: Column(
                    children: [
                      _VatStmtRow(l10n.booksTotalSalesVatInclusive, totalSales),
                      _VatStmtRow(l10n.booksOutputVatCollected, outputVat),
                      _VatStmtRow(l10n.booksInputVatOnPurchases, -inputVat),
                      _VatStmtTotal(l10n.booksNetVatDueToRra, netPayable),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Handoff `.stmt-row` — label left, mono value right.
class _VatStmtRow extends StatelessWidget {
  const _VatStmtRow(this.label, this.value);

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Text(
              label,
              style: AccountingTokens.sans(
                fontSize: 14,
                color: AccountingTokens.ink1,
              ),
            ),
          ),
          SizedBox(
            width: 130,
            child: Text(
              money(value),
              textAlign: TextAlign.right,
              style: AccountingTokens.mono(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Handoff `.stmt-total` — shaded footer row.
class _VatStmtTotal extends StatelessWidget {
  const _VatStmtTotal(this.label, this.value);

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        color: AccountingTokens.surface2,
        borderRadius: BorderRadius.circular(AccountingTokens.radiusMd),
        border: Border.all(color: AccountingTokens.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Text(
              label,
              style: AccountingTokens.sans(
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          SizedBox(
            width: 130,
            child: Text(
              money(value),
              textAlign: TextAlign.right,
              style: AccountingTokens.mono(
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AccountingFinancialStatementsView extends ConsumerWidget {
  const AccountingFinancialStatementsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final StatementsTab tab = ref.watch(statementsTabProvider);
    final accounts = ref.watch(accountingAccountsProvider);
    final journal = ref.watch(accountingJournalProvider);
    final pl = incomeStatement(accounts);
    final bs = balanceSheet(accounts);
    final liquidBalances = ref.watch(accountingLiquidBalancesProvider);
    final cf = cashFlowFromJournal(journal, accounts);
    // Without the chart every movement would count as operating.
    final cfSplit = accounts.isEmpty ? null : cf;
    final entityName = ref.watch(selectedBusinessProvider)?.name ?? '';
    final period = ref.watch(accountingPeriodLabelProvider);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: l10n.reports,
            title: l10n.booksFinancialStatements,
            subtitle: entityName.isNotEmpty ? '$entityName · $period' : period,
          ),
          Wrap(
            spacing: 6,
            children: StatementsTab.values.map((t) {
              final label = switch (t) {
                StatementsTab.income => l10n.booksIncomeStatement,
                StatementsTab.balance => l10n.booksBalanceSheet,
                StatementsTab.cashFlow => l10n.booksCashFlow,
              };
              final on = tab == t;
              return ChoiceChip(
                label: Text(label),
                selected: on,
                onSelected: (_) =>
                    ref.read(statementsTabProvider.notifier).state = t,
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          AccountingCard(
            padding: const EdgeInsets.all(24),
            child: switch (tab) {
              StatementsTab.income => _StmtBody(
                entityName: entityName,
                rows: [
                  _StmtRow(l10n.booksNetRevenue, pl.netRevenue),
                  _StmtRow(l10n.booksCogs, -pl.cogs),
                  _StmtRow(l10n.booksGrossProfit, pl.grossProfit),
                  _StmtRow(l10n.booksOperatingExpenses, -pl.totalOpex),
                  _StmtRow(
                    profitOrLossLabel(pl.netIncome),
                    pl.netIncome,
                    total: true,
                  ),
                ],
              ),
              StatementsTab.balance => _StmtBody(
                entityName: entityName,
                rows: [
                  _StmtRow(l10n.booksTotalAssets, bs.totalAssets),
                  for (final b in liquidBalances)
                    _StmtRow(
                      moneyAccountLabel(l10n, b.code),
                      b.bal,
                      indent: true,
                    ),
                  _StmtRow(l10n.booksTotalLiabilities, bs.totalLiab),
                  _StmtRow(l10n.booksTotalEquity, bs.totalEquity),
                  _StmtRow(
                    l10n.booksLiabilitiesPlusEquity,
                    bs.totalLiabEquity,
                    total: true,
                  ),
                ],
                balanced: bs.totalAssets == bs.totalLiabEquity,
              ),
              StatementsTab.cashFlow => _StmtBody(
                entityName: entityName,
                rows: [
                  _StmtRow(l10n.booksOperatingActivities, cfSplit?.operating),
                  _StmtRow(l10n.booksInvestingActivities, cfSplit?.investing),
                  _StmtRow(l10n.booksFinancingActivities, cfSplit?.financing),
                  _StmtRow(
                    l10n.booksNetChangeInCash,
                    cf.netChange,
                    total: true,
                  ),
                ],
              ),
            },
          ),
        ],
      ),
    );
  }
}

class _StmtRow {
  const _StmtRow(
    this.label,
    this.value, {
    this.total = false,
    this.indent = false,
  });

  final String label;

  /// Null while it cannot be worked out yet.
  final int? value;
  final bool total;

  String get amount => value == null ? '…' : money(value!);
  bool get isNegative => (value ?? 0) < 0;

  /// A part of the row above it (e.g. Cash under Total assets): inset and
  /// quieter.
  final bool indent;
}

class _StmtBody extends StatelessWidget {
  const _StmtBody({
    required this.rows,
    this.balanced = false,
    this.entityName = '',
  });

  final List<_StmtRow> rows;
  final bool balanced;
  final String entityName;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (entityName.isNotEmpty)
          Text(
            entityName.toUpperCase(),
            style: AccountingTokens.sans(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1 * 12,
            ),
            textAlign: TextAlign.center,
          ),
        const SizedBox(height: 20),
        for (final r in rows)
          Builder(
            builder: (context) {
              if (r.indent) {
                return Padding(
                  padding: const EdgeInsets.only(left: 16, top: 2, bottom: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        r.label,
                        style: AccountingTokens.sans(
                          fontSize: 13,
                          color: AccountingTokens.ink2,
                        ),
                      ),
                      Text(
                        r.amount,
                        style: AccountingTokens.mono(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: r.isNegative
                              ? AccountingTokens.lossInk
                              : AccountingTokens.ink2,
                        ),
                      ),
                    ],
                  ),
                );
              }
              final loss = r.total && r.isNegative;
              final emphasis = loss
                  ? AccountingTokens.lossInk
                  : AccountingTokens.ink1;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      r.label,
                      style: AccountingTokens.sans(
                        fontSize: 14,
                        fontWeight: r.total ? FontWeight.w800 : FontWeight.w500,
                        color: r.total ? emphasis : AccountingTokens.ink1,
                      ),
                    ),
                    Text(
                      r.amount,
                      style: AccountingTokens.mono(
                        fontSize: r.total ? 19 : 14,
                        fontWeight: r.total ? FontWeight.w800 : FontWeight.w600,
                        color: r.total ? emphasis : AccountingTokens.ink1,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        if (balanced)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              context.flipperL10n.booksBalancedAssetsEqual,
              style: AccountingTokens.sans(
                fontSize: 12,
                color: AccountingTokens.gainInk,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }
}

class AccountingTrialBalanceView extends ConsumerWidget {
  const AccountingTrialBalanceView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final accounts = ref.watch(accountingAccountsProvider);
    final tb = trialBalance(accounts);
    final period = ref.watch(accountingPeriodLabelProvider);
    final currency = ref.watch(accountingCurrencyProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: l10n.reports,
            title: l10n.booksTrialBalance,
            subtitle: l10n.booksAsOfPeriod(currency, period),
            actions: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: AccountingTokens.gainTint,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  tb.balanced ? l10n.booksInBalance : l10n.booksOutOfBalance,
                  style: AccountingTokens.sans(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: tb.balanced
                        ? AccountingTokens.gainInk
                        : AccountingTokens.lossInk,
                  ),
                ),
              ),
            ],
          ),
          AccountingCard(
            child: Column(
              children: [
                if (tb.rows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.booksNoAccountsYet,
                      style: AccountingTokens.sans(
                        color: AccountingTokens.ink3,
                      ),
                    ),
                  ),
                for (final r in tb.rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 50,
                          child: Text(
                            r.account.code,
                            style: AccountingTokens.mono(fontSize: 12),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            r.account.name,
                            style: AccountingTokens.sans(fontSize: 13.5),
                          ),
                        ),
                        SizedBox(
                          width: 100,
                          child: Text(
                            r.dr > 0 ? money(r.dr) : '—',
                            style: AccountingTokens.mono(
                              fontSize: 13,
                              color: AccountingTokens.drInk,
                            ),
                            textAlign: TextAlign.right,
                          ),
                        ),
                        SizedBox(
                          width: 100,
                          child: Text(
                            r.cr > 0 ? money(r.cr) : '—',
                            style: AccountingTokens.mono(
                              fontSize: 13,
                              color: AccountingTokens.crInk,
                            ),
                            textAlign: TextAlign.right,
                          ),
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.booksTotals,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      SizedBox(
                        width: 100,
                        child: Text(
                          money(tb.totDr),
                          style: AccountingTokens.mono(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: AccountingTokens.drInk,
                          ),
                          textAlign: TextAlign.right,
                        ),
                      ),
                      SizedBox(
                        width: 100,
                        child: Text(
                          money(tb.totCr),
                          style: AccountingTokens.mono(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: AccountingTokens.crInk,
                          ),
                          textAlign: TextAlign.right,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class AccountingChartOfAccountsView extends ConsumerWidget {
  const AccountingChartOfAccountsView({super.key});

  static List<(AccountType, String)> _typeOrderFor(
    FlipperAppLocalizations l10n,
  ) => [
    (AccountType.asset, l10n.booksAssets),
    (AccountType.liability, l10n.booksLiabilities),
    (AccountType.equity, l10n.booksEquity),
    (AccountType.income, l10n.booksIncome),
    (AccountType.expense, l10n.booksExpenses),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final typeOrder = _typeOrderFor(l10n);
    final accounts = ref.watch(accountingAccountsProvider);
    final typeFilter = ref.watch(coaTypeFilterProvider);
    final filteredTypes = typeFilter == null
        ? typeOrder
        : typeOrder.where((t) => t.$1 == typeFilter).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: l10n.booksSetup,
            title: l10n.booksChartOfAccounts,
            subtitle: l10n.booksCoaSubtitle('${accounts.length}'),
            actions: [
              PopupMenuButton<AccountType?>(
                tooltip: l10n.booksFilterByType,
                offset: const Offset(0, 40),
                onSelected: (t) =>
                    ref.read(coaTypeFilterProvider.notifier).state = t,
                itemBuilder: (context) => [
                  PopupMenuItem<AccountType?>(
                    value: null,
                    child: Text(l10n.booksAllTypes),
                  ),
                  for (final (type, label) in typeOrder)
                    PopupMenuItem(value: type, child: Text(label)),
                ],
                child: AccountingButton(
                  label: typeFilter == null
                      ? l10n.booksFilter
                      : typeOrder.firstWhere((t) => t.$1 == typeFilter).$2,
                  icon: Icons.filter_list,
                  small: true,
                ),
              ),
              AccountingButton(
                label: l10n.booksAddAccount,
                icon: Icons.add,
                primary: true,
                small: true,
                onPressed: () {
                  ref.read(createAccountModalProvider.notifier).state =
                      const CreateAccountModalRequest();
                },
              ),
            ],
          ),
          AccountingCard(
            child: Column(
              children: [
                for (final (type, label) in filteredTypes) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    color: AccountingTokens.surface2,
                    child: Text(
                      label,
                      style: AccountingTokens.sans(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  for (final a in accounts.where((x) => x.type == type))
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 50,
                            child: Text(
                              a.code,
                              style: AccountingTokens.mono(fontSize: 12),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              a.name,
                              style: AccountingTokens.sans(fontSize: 13.5),
                            ),
                          ),
                          AccountTypePill(type: a.type),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              a.sub,
                              style: AccountingTokens.sans(
                                fontSize: 12,
                                color: AccountingTokens.ink3,
                              ),
                            ),
                          ),
                          Text(
                            a.contra ? '(${money(a.bal)})' : money(a.bal),
                            style: AccountingTokens.mono(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: a.contra
                                  ? AccountingTokens.lossInk
                                  : AccountingTokens.ink1,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Re-reads the journal after a bank-rec post, except on Ditto: its change
/// feed already brings the entry in, and invalidating there tore the shared
/// ledger source down and read the whole journal again from cold.
void _refreshJournalUnlessLive(WidgetRef ref) {
  if (ref.read(accountingUseDittoForLedgerProvider)) return;
  ref.invalidate(journalEntriesStreamProvider);
  ref.invalidate(journalEntriesThroughPeriodEndProvider);
}
