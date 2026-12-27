import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, showFlipperMessage;
import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/all_apps_sheet.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_tour.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_icon.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

class AccountingTopbar extends ConsumerWidget {
  const AccountingTopbar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AccountingView view = ref.watch(accountingViewProvider);
    final period = ref.watch(accountingPeriodLabelProvider);
    final pending = ref.watch(pendingCountProvider);
    final bellUnread = pending > 0 && !ref.watch(notificationsReadProvider);

    return Container(
      height: AccountingTokens.topbarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: AccountingTokens.surface,
        border: Border(bottom: BorderSide(color: AccountingTokens.line)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 900;
          final hideSearch = constraints.maxWidth < 720;

          return Row(
            children: [
              Flexible(
                flex: compact ? 1 : 0,
                child: _Breadcrumb(
                  section: view.sectionLabel(context.flipperL10n),
                  label: view.localizedLabel(context.flipperL10n),
                ),
              ),
              const Spacer(),
              if (!hideSearch) ...[
                const _TopSearchField(),
                const SizedBox(width: 16),
              ],
              _PeriodButton(label: period),
              const SizedBox(width: 8),
              _NotificationsButton(
                showDot: bellUnread,
                pending: pending,
                onMarkRead: () {
                  ref.read(notificationsReadProvider.notifier).state = true;
                  showFlipperMessage(
                    context,
                    context.flipperL10n.booksAllCaughtUp,
                    detail: context.flipperL10n.booksNotificationsMarkedRead,
                    tone: FlipperMessageTone.success,
                  );
                },
                onOpenJournal: () {
                  ref.read(accountingViewProvider.notifier).state =
                      AccountingView.journal;
                  ref.read(journalFilterProvider.notifier).state =
                      JournalFilter.pending;
                },
              ),
              const SizedBox(width: 4),
              const _AppsButton(),
            ],
          );
        },
      ),
    );
  }
}

class _Breadcrumb extends StatelessWidget {
  const _Breadcrumb({required this.section, required this.label});

  final String section;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          section,
          style: AccountingTokens.sans(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AccountingTokens.ink3,
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 9),
          child: AccountingIcon(
            icon: AccIcon.chevRight,
            size: 14,
            color: AccountingTokens.ink3,
          ),
        ),
        Text(
          label,
          style: AccountingTokens.sans(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: AccountingTokens.ink1,
          ),
        ),
      ],
    );
  }
}

class _TopSearchField extends ConsumerStatefulWidget {
  const _TopSearchField();

  @override
  ConsumerState<_TopSearchField> createState() => _TopSearchFieldState();
}

class _TopSearchFieldState extends ConsumerState<_TopSearchField> {
  static const _debounce = Duration(milliseconds: 200);

  final _focusNode = FocusNode();
  final _controller = TextEditingController();
  final _link = LayerLink();
  OverlayEntry? _overlay;
  Timer? _timer;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
    HardwareKeyboard.instance.addHandler(_onKey);
    // The query is auto-disposed and the dropdown opens a frame after the
    // debounce publishes it: hold it for the field's life so it survives.
    ref.listenManual(accountingSearchQueryProvider, (_, _) {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timer?.cancel();
    _removeOverlay();
    _focusNode.removeListener(_onFocus);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!mounted) return;
    setState(() => _focused = _focusNode.hasFocus);
  }

  /// Ctrl+K / ⌘K focuses the field; Esc closes the results, or cancels a
  /// search still waiting out its debounce in this field.
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final kb = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyK &&
        (kb.isControlPressed || kb.isMetaPressed)) {
      _focusNode.requestFocus();
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      final pending = (_timer?.isActive ?? false) && _focusNode.hasFocus;
      if (_overlay == null && !pending) return false;
      _close(clear: false);
      return true;
    }
    return false;
  }

  void _onChanged(String text) {
    _timer?.cancel();
    final empty = text.trim().length < accountingSearchMinChars;
    if (empty) {
      // Nothing to search: close at once and drop the query.
      ref.read(accountingSearchQueryProvider.notifier).state = '';
      _removeOverlay();
      return;
    }
    _timer = Timer(_debounce, () {
      if (!mounted) return;
      ref.read(accountingSearchQueryProvider.notifier).state = text;
      _showOverlay();
    });
  }

  void _showOverlay() {
    if (_overlay != null) return;
    final entry = OverlayEntry(builder: _buildOverlay);
    _overlay = entry;
    Overlay.of(context).insert(entry);
  }

  void _removeOverlay() {
    _overlay?.remove();
    _overlay?.dispose();
    _overlay = null;
  }

  void _close({required bool clear}) {
    _timer?.cancel();
    _removeOverlay();
    if (clear) {
      _controller.clear();
      ref.read(accountingSearchQueryProvider.notifier).state = '';
    }
  }

  void _open(AccountingSearchResult r) {
    // The list view that owns the row takes this, clears any filter hiding
    // it, scrolls to it and highlights it.
    if (r.kind != AccountingSearchKind.account) {
      ref.read(accountingFocusProvider.notifier).state = AccountingFocus(
        kind: r.kind,
        key: r.rowKey,
      );
    }
    switch (r.kind) {
      case AccountingSearchKind.journal:
        // Searching while an account's ledger is open, for an entry that
        // posted to that account: stay in the ledger and show the posting.
        if (!_postsToOpenLedger(r)) {
          ref.read(accountingViewProvider.notifier).state =
              AccountingView.journal;
        }
      case AccountingSearchKind.customer:
        ref.read(accountingViewProvider.notifier).state =
            AccountingView.customers;
      case AccountingSearchKind.supplier:
        ref.read(accountingViewProvider.notifier).state =
            AccountingView.suppliers;
      case AccountingSearchKind.account:
        ref.read(ledgerAccountCodeProvider.notifier).state = r.key;
        ref.read(accountingViewProvider.notifier).state = AccountingView.ledger;
      case AccountingSearchKind.invoice:
        ref.read(accountingViewProvider.notifier).state =
            AccountingView.invoices;
      case AccountingSearchKind.bill:
        ref.read(accountingViewProvider.notifier).state = AccountingView.bills;
    }
    _close(clear: true);
    _focusNode.unfocus();
  }

  bool _postsToOpenLedger(AccountingSearchResult r) {
    if (ref.read(accountingViewProvider) != AccountingView.ledger) return false;
    final code = ref.read(ledgerAccountCodeProvider);
    for (final e in ref.read(accountingJournalProvider)) {
      if ((e.uuid ?? e.id) != r.rowKey) continue;
      return e.status == JournalStatus.posted &&
          e.lines.any((l) => l.ac == code);
    }
    return false;
  }

  void _submit(String text) {
    // Enter can beat the debounce: search what was submitted, not the last
    // query the timer published.
    _timer?.cancel();
    ref.read(accountingSearchQueryProvider.notifier).state = text;
    final results = ref.read(accountingSearchResultsProvider);
    if (results.isNotEmpty) _open(results.first);
  }

  Widget _buildOverlay(BuildContext context) {
    return Stack(
      children: [
        // Click anywhere outside to close.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => _close(clear: false),
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          offset: const Offset(0, 8),
          child: Align(
            alignment: Alignment.topLeft,
            child: _SearchResults(onSelect: _open),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(link: _link, child: _buildField(context));
  }

  Widget _buildField(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: 280,
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _focused ? AccountingTokens.surface : AccountingTokens.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _focused ? AccountingTokens.accent : AccountingTokens.line,
          width: 1.5,
        ),
        boxShadow: _focused
            ? [
                BoxShadow(
                  color: AccountingTokens.accentTint,
                  blurRadius: 0,
                  spreadRadius: 4,
                ),
              ]
            : null,
      ),
      child: Row(
        children: [
          const AccountingIcon(
            icon: AccIcon.search,
            size: 17,
            color: AccountingTokens.ink3,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              focusNode: _focusNode,
              controller: _controller,
              onChanged: _onChanged,
              onSubmitted: _submit,
              textInputAction: TextInputAction.search,
              style: AccountingTokens.sans(
                fontSize: 14,
                color: AccountingTokens.ink1,
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: context.flipperL10n.booksSearchPlaceholder,
                hintStyle: AccountingTokens.sans(
                  fontSize: 14,
                  color: AccountingTokens.ink4,
                ),
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: AccountingTokens.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AccountingTokens.line),
            ),
            child: Text(
              '⌘K',
              style: AccountingTokens.mono(
                fontSize: 11,
                color: AccountingTokens.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The dropdown. The only widget that watches the search results, so data
/// changes recompute them only while it is open.
class _SearchResults extends ConsumerWidget {
  const _SearchResults({required this.onSelect});

  final ValueChanged<AccountingSearchResult> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final results = ref.watch(accountingSearchResultsProvider);
    return Material(
      color: AccountingTokens.surface,
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 360,
          maxWidth: 360,
          maxHeight: 360,
        ),
        child: results.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  context.flipperL10n.booksSearchNoMatches,
                  style: AccountingTokens.sans(
                    fontSize: 13,
                    color: AccountingTokens.ink3,
                  ),
                ),
              )
            : ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: results.length,
                itemBuilder: (context, i) {
                  final r = results[i];
                  return InkWell(
                    onTap: () => onSelect(r),
                    hoverColor: AccountingTokens.surface2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AccountingTokens.sans(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: AccountingTokens.ink1,
                            ),
                          ),
                          Text(
                            r.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AccountingTokens.sans(
                              fontSize: 12,
                              color: AccountingTokens.ink3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// The months the period menu lists: the shown year's, then this year's when
/// another one is shown, else the end of last year (up to twelve months back),
/// so that December can be closed in January.
///
/// No further back: old bank entries have no year and show in any year picked.
@visibleForTesting
List<(int, List<DateTime>)> periodMenuMonths(DateTime shown, DateTime now) {
  List<DateTime> months(int year, {int from = 1}) => [
    for (var month = from; month <= 12; month++) DateTime(year, month),
  ];
  return [
    (shown.year, months(shown.year)),
    if (shown.year != now.year)
      (now.year, months(now.year))
    else if (now.month < 12)
      (now.year - 1, months(now.year - 1, from: now.month + 1)),
  ];
}

class _PeriodButton extends ConsumerWidget {
  const _PeriodButton({required this.label});

  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (_, end) = ref.watch(accountingDateRangeProvider);
    final years = periodMenuMonths(end, DateTime.now());

    return PopupMenuButton<DateTime>(
      tooltip: context.flipperL10n.booksFiscalPeriod,
      offset: const Offset(0, 44),
      // One year fits; the rest scrolls. A taller menu would cover the button.
      constraints: const BoxConstraints(
        minWidth: 112,
        maxWidth: 280,
        maxHeight: 600,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: (monthStart) {
        final monthEnd = DateTime(monthStart.year, monthStart.month + 1, 0);
        ref.read(accountingDateRangeProvider.notifier).state = (
          monthStart,
          monthEnd,
        );
        showFlipperMessage(
          context,
          context.flipperL10n.booksPeriodChanged,
          detail: DateFormat('MMM yyyy').format(monthStart),
          tone: FlipperMessageTone.success,
        );
      },
      itemBuilder: (context) => [
        for (final (year, months) in years) ...[
          PopupMenuItem<DateTime>(
            enabled: false,
            child: Text(
              context.flipperL10n.booksFiscalPeriodYear('$year'),
              style: AccountingTokens.sans(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AccountingTokens.ink3,
                letterSpacing: 0.05 * 11,
              ),
            ),
          ),
          for (final month in months)
            PopupMenuItem(
              value: month,
              child: Text(DateFormat('MMM yyyy').format(month)),
            ),
        ],
      ],
      child: Material(
        color: AccountingTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AccountingTokens.line, width: 1.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: AccountingTokens.surface2,
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const AccountingIcon(
                    icon: AccIcon.calendar,
                    size: 17,
                    color: AccountingTokens.accent,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    label,
                    style: AccountingTokens.sans(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AccountingTokens.ink1,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const AccountingIcon(
                    icon: AccIcon.chevDown,
                    size: 15,
                    color: AccountingTokens.ink3,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the app launcher: Books → POS on the web, the dashboard's All apps
/// sheet when Books runs inside the native app.
class _AppsButton extends StatelessWidget {
  const _AppsButton();

  @override
  Widget build(BuildContext context) {
    final label = context.flipperL10n.allApps;
    return Tooltip(
      message: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('books-topbar-apps'),
          borderRadius: BorderRadius.circular(10),
          hoverColor: AccountingTokens.surface2,
          onTap: () => AllAppsSheet.open(context),
          child: Semantics(
            button: true,
            label: label,
            child: const AppLauncherTourTarget(
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: AppLauncherIcon(color: AccountingTokens.ink2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationsButton extends StatelessWidget {
  const _NotificationsButton({
    required this.showDot,
    required this.pending,
    required this.onMarkRead,
    required this.onOpenJournal,
  });

  final bool showDot;
  final int pending;
  final VoidCallback onMarkRead;
  final VoidCallback onOpenJournal;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return PopupMenuButton<String>(
      tooltip: l10n.booksNotifications,
      offset: const Offset(0, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: (value) {
        if (value == 'read') {
          onMarkRead();
        } else if (value == 'journal') {
          onOpenJournal();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          enabled: false,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.booksNotifications,
                  style: AccountingTokens.sans(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AccountingTokens.ink3,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  onMarkRead();
                },
                child: Text(l10n.booksMarkAllRead),
              ),
            ],
          ),
        ),
        if (pending > 0)
          PopupMenuItem(
            value: 'journal',
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const AccountingIcon(icon: AccIcon.receipt, size: 20),
              title: Text(l10n.booksEntriesAwaitingApprovalTitle),
              subtitle: Text(l10n.booksReviewPendingPostings),
            ),
          )
        else
          PopupMenuItem(
            enabled: false,
            child: Text(l10n.booksNoNewNotifications),
          ),
      ],
      child: Tooltip(
        message: l10n.booksNotifications,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            hoverColor: AccountingTokens.surface2,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  const AccountingIcon(
                    icon: AccIcon.bell,
                    size: 19,
                    color: AccountingTokens.ink2,
                  ),
                  if (showDot)
                    Positioned(
                      top: 8,
                      right: 9,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: AccountingTokens.loss,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: AccountingTokens.surface,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
