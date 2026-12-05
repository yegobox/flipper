import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flipper_web/modules/accounting/widgets/status_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AccountingJournalView extends ConsumerStatefulWidget {
  const AccountingJournalView({
    super.key,
    required this.onNewEntry,
    required this.onRecordExpense,
  });

  final VoidCallback onNewEntry;
  final VoidCallback onRecordExpense;

  @override
  ConsumerState<AccountingJournalView> createState() =>
      _AccountingJournalViewState();
}

class _AccountingJournalViewState extends ConsumerState<AccountingJournalView> {
  /// Rows are built lazily and wrap, so their height is unknown until built.
  /// Landing on a far entry jumps by the height of the rows built so far, one
  /// jump a frame, until the entry is built; this caps the jumps.
  static const _maxScrollSteps = 12;
  static const _highlightFor = Duration(seconds: 3);

  final _scroll = ScrollController();
  final _listKey = GlobalKey();
  final _highlightRowKey = GlobalKey();
  String? _highlightKey;
  bool _scrollPending = false;
  Timer? _highlightTimer;

  VoidCallback get onNewEntry => widget.onNewEntry;
  VoidCallback get onRecordExpense => widget.onRecordExpense;

  @override
  void initState() {
    super.initState();
    // Search switched to this view: the request is already waiting.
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

  /// Clears the filters that could hide the entry, then marks it for the next
  /// build to scroll to and tint.
  void _takeFocus(AccountingFocus? focus) {
    if (focus == null || focus.kind != AccountingSearchKind.journal) return;
    ref.read(accountingFocusProvider.notifier).state = null;
    final found = ref
        .read(accountingJournalProvider)
        .any((e) => (e.uuid ?? e.id) == focus.key);
    if (!found) return;

    ref.read(journalFilterProvider.notifier).state = JournalFilter.all;
    ref.read(journalSourceFilterProvider.notifier).state = null;
    _highlightTimer?.cancel();
    setState(() {
      _highlightKey = focus.key;
      _scrollPending = true;
    });
    _highlightTimer = Timer(_highlightFor, () {
      if (mounted) setState(() => _highlightKey = null);
    });
  }

  void _scrollToHighlight(int index) {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollStep(index, _maxScrollSteps),
    );
  }

  /// One frame of landing on row [index]: centre it if it is built, otherwise
  /// jump toward it by the average height of the rows that are built.
  void _scrollStep(int index, int stepsLeft) {
    if (!mounted || !_scroll.hasClients) return;
    final rowContext = _highlightRowKey.currentContext;
    if (rowContext != null) {
      Scrollable.ensureVisible(
        rowContext,
        alignment: 0.3,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }
    final list = _listKey.currentContext?.findRenderObject();
    if (stepsLeft <= 0 || list is! RenderSliverMultiBoxAdaptor) return;
    final first = list.firstChild;
    final last = list.lastChild;
    if (first == null || last == null) return;
    final firstIndex = list.indexOf(first);
    final lastIndex = list.indexOf(last);
    final top = list.childScrollOffset(first)!;
    final bottom = list.childScrollOffset(last)! + last.size.height;
    final rowHeight = (bottom - top) / (lastIndex - firstIndex + 1);
    final viewport = RenderAbstractViewport.of(first);
    // Scroll offset that puts the target's top at the top of the screen.
    final double target;
    if (index > lastIndex) {
      final lastTop = viewport.getOffsetToReveal(last, 0).offset;
      target = lastTop + last.size.height + (index - lastIndex - 1) * rowHeight;
    } else {
      final firstTop = viewport.getOffsetToReveal(first, 0).offset;
      target = firstTop - (firstIndex - index) * rowHeight;
    }
    final position = _scroll.position;
    _scroll.jumpTo(
      (target - position.viewportDimension * 0.3).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollStep(index, stepsLeft - 1),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AccountingFocus?>(accountingFocusProvider, (_, next) {
      _takeFocus(next);
    });
    final l10n = context.flipperL10n;
    final filter = ref.watch(journalFilterProvider);
    final sourceFilter = ref.watch(journalSourceFilterProvider);
    final pending = ref.watch(pendingCountProvider);
    final isLoading = ref.watch(accountingLoadingProvider);

    final journal = ref.watch(accountingJournalProvider);
    final sources =
        journal.map((e) => e.src).where((s) => s.isNotEmpty).toSet().toList()
          ..sort();
    final currency = ref.watch(accountingCurrencyProvider);
    final accountMap = {
      for (final a in ref.watch(accountingAccountsProvider)) a.code: a,
    };

    final list = journal.where((e) {
      final statusOk = switch (filter) {
        JournalFilter.all => true,
        JournalFilter.posted => e.status == JournalStatus.posted,
        JournalFilter.pending => e.status == JournalStatus.pending,
        JournalFilter.draft => e.status == JournalStatus.draft,
      };
      final sourceOk = sourceFilter == null || e.src == sourceFilter;
      return statusOk && sourceOk;
    }).toList();

    final highlightKey = _highlightKey;
    if (_scrollPending && highlightKey != null) {
      _scrollPending = false;
      final at = list.indexWhere((e) => (e.uuid ?? e.id) == highlightKey);
      if (at >= 0) _scrollToHighlight(at);
    }

    // A busy business has thousands of entries a month: build only the rows
    // on screen.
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
                      title: l10n.booksJournalEntries,
                      subtitle: l10n.booksJournalSubtitle(currency),
                      actions: [
                        // A null item value reads as "menu dismissed" and
                        // never reaches onSelected, so All sources uses ''.
                        PopupMenuButton<String>(
                          tooltip: l10n.booksFilterBySource,
                          offset: const Offset(0, 40),
                          onSelected: (src) =>
                              ref
                                  .read(journalSourceFilterProvider.notifier)
                                  .state = src.isEmpty
                              ? null
                              : src,
                          itemBuilder: (context) => [
                            PopupMenuItem<String>(
                              value: '',
                              child: Text(l10n.booksAllSources),
                            ),
                            for (final src in sources)
                              PopupMenuItem(value: src, child: Text(src)),
                          ],
                          child: AccountingButton(
                            label: sourceFilter ?? l10n.booksFilter,
                            icon: Icons.filter_list,
                            small: true,
                          ),
                        ),
                        AccountingButton(
                          label: l10n.booksRecordExpense,
                          icon: Icons.account_balance_wallet_outlined,
                          small: true,
                          onPressed: onRecordExpense,
                        ),
                        AccountingButton(
                          label: l10n.booksNewJournalEntry,
                          icon: Icons.add,
                          primary: true,
                          onPressed: onNewEntry,
                        ),
                      ],
                    ),
                    if (isLoading)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: LinearProgressIndicator(),
                      ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ...JournalFilter.values.map((f) {
                          final label = switch (f) {
                            JournalFilter.all => l10n.booksFilterAll,
                            JournalFilter.posted => l10n.booksFilterPosted,
                            JournalFilter.pending => l10n.booksFilterPending,
                            JournalFilter.draft => l10n.booksFilterDrafts,
                          };
                          final on = filter == f;
                          return ChoiceChip(
                            label: Text(
                              f == JournalFilter.pending && pending > 0
                                  ? '$label ($pending)'
                                  : label,
                              style: AccountingTokens.sans(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: on
                                    ? AccountingTokens.accent
                                    : AccountingTokens.ink2,
                              ),
                            ),
                            selected: on,
                            onSelected: (_) =>
                                ref.read(journalFilterProvider.notifier).state =
                                    f,
                            selectedColor: AccountingTokens.accentTint,
                            backgroundColor: AccountingTokens.surface,
                            side: BorderSide(
                              color: on
                                  ? AccountingTokens.accent
                                  : AccountingTokens.line,
                            ),
                          );
                        }),
                        if (pending > 0)
                          Text(
                            l10n.booksEntriesAwaitingApproval(pending),
                            style: AccountingTokens.sans(
                              fontSize: 13,
                              color: AccountingTokens.warnAmber,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
              if (list.isEmpty)
                SliverToBoxAdapter(
                  child: AccountingCard(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            l10n.booksNoEntriesMatchFilter,
                            style: AccountingTokens.sans(
                              fontSize: 13.5,
                              color: AccountingTokens.ink3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                SliverAccountingCard(
                  sliver: SliverList.builder(
                    key: _listKey,
                    itemCount: list.length,
                    itemBuilder: (context, i) {
                      final e = list[i];
                      final isTarget = (e.uuid ?? e.id) == highlightKey;
                      return _JournalRow(
                        key: isTarget ? _highlightRowKey : null,
                        entry: e,
                        accountMap: accountMap,
                        highlight: isTarget,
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

class _JournalRow extends StatelessWidget {
  const _JournalRow({
    super.key,
    required this.entry,
    required this.accountMap,
    this.highlight = false,
  });

  final JournalEntry entry;
  final Map<String, Account> accountMap;

  /// Tinted while a search result is pointing at this entry.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = jeTotals(entry);
    return Container(
      color: highlight ? AccountingTokens.accentTint : null,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.id,
                  style: AccountingTokens.mono(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AccountingTokens.accent,
                  ),
                ),
                Text(
                  '${entry.date} · ${entry.ref}',
                  style: AccountingTokens.sans(
                    fontSize: 11.5,
                    color: AccountingTokens.ink3,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.memo,
                  style: AccountingTokens.sans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text.rich(
                  TextSpan(
                    children: [
                      for (var i = 0; i < entry.lines.length; i++) ...[
                        if (i > 0)
                          TextSpan(
                            text: ' · ',
                            style: AccountingTokens.sans(
                              fontSize: 12,
                              color: AccountingTokens.ink3,
                            ),
                          ),
                        TextSpan(
                          text:
                              '${entry.lines[i].dr > 0 ? context.flipperL10n.booksDrAbbr : context.flipperL10n.booksCrAbbr} ${acctName(entry.lines[i].ac, accountMap)}',
                          style: AccountingTokens.sans(
                            fontSize: 12,
                            color: entry.lines[i].dr > 0
                                ? AccountingTokens.drInk
                                : AccountingTokens.crInk,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AccountingTokens.surface2,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    entry.src,
                    style: AccountingTokens.sans(
                      fontSize: 11.5,
                      color: AccountingTokens.ink2,
                    ),
                  ),
                ),
                StatusPill(status: entry.status),
                Text(
                  money(t.dr),
                  style: AccountingTokens.mono(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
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
