import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, showFlipperMessage;
import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_inline_search.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_show_more.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_backend_config.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_poster.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_documents_repository.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_icon.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_kpi_card.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flipper_web/modules/accounting/widgets/doc_status_pill.dart';
import 'package:flipper_web/modules/accounting/widgets/v3_doc_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Invoice/bill editor, preview, and payment panels at the shell right edge.
class AccountingBillingPanelHost extends ConsumerWidget {
  const AccountingBillingPanelHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(accountingViewProvider, (_, view) {
      if (view != AccountingView.invoices && view != AccountingView.bills) {
        ref.read(billingUiProvider.notifier).state = null;
      }
    });

    final ui = ref.watch(billingUiProvider);
    if (ui == null) return const SizedBox.shrink();

    final docs = ui.kind == DocKind.invoice
        ? ref.watch(accountingInvoicesProvider)
        : ref.watch(accountingBillsProvider);
    final repo = ref.read(accountingDocumentsRepositoryProvider);
    final isInvoice = ui.kind == DocKind.invoice;

    void close() => ref.read(billingUiProvider.notifier).state = null;

    void open(BillingUiState state) =>
        ref.read(billingUiProvider.notifier).state = state;

    Future<void> saveDoc(AccountingDocument doc, String mode) async {
      final businessId = ref.read(accountingBusinessIdProvider);
      if (businessId.isEmpty) return;

      // Edits carry the document id; only a new document is matched by
      // number, and a number already in use is refused rather than letting
      // the new bill overwrite (or merge into) another one.
      final AccountingDocument? existing;
      if (doc.uuid != null) {
        existing = docs.where((d) => d.uuid == doc.uuid).firstOrNull;
      } else {
        if (docs.any((d) => d.id == doc.id)) {
          if (context.mounted) {
            showFlipperMessage(
              context,
              context.flipperL10n.booksDocAlreadyExists(doc.id),
              detail: context.flipperL10n.booksUseAnotherNumber,
              tone: FlipperMessageTone.warning,
            );
          }
          return;
        }
        existing = null;
      }
      final toSave = doc.copyWith(
        uuid: existing?.uuid,
        source: existing?.source,
        purchaseId: existing?.purchaseId,
      );
      await repo.upsertDocument(
        businessId: businessId,
        kind: ui.kind,
        doc: toSave,
      );

      final currency = ref.read(accountingCurrencyProvider);
      // Purchase and cashbook bills were posted by their own poster when they
      // were recorded; posting again here would book the debt twice.
      final postedElsewhere =
          toSave.source != null || toSave.purchaseId != null;
      if (mode == 'send' && !postedElsewhere) {
        final accounts = ref.read(accountingAccountsProvider);
        final poster = DocumentJournalPoster(
          ref.read(accountingLedgerRepositoryProvider),
          accounts,
        );
        if (isInvoice) {
          await poster.postInvoiceSent(businessId: businessId, doc: doc);
        } else {
          // Unknown position keeps booking the VAT to 2100, as before.
          final vat = await ref.read(booksVatPositionProvider.future);
          await poster.postBillRecorded(
            businessId: businessId,
            doc: doc,
            capitalizeVat: vat?.vatIsCost ?? false,
          );
        }
        appendAuditLog(
          ref,
          action: 'created',
          target: doc.id,
          detail: isInvoice
              ? 'Invoice to ${doc.who} ($currency ${money(docTotals(doc.lines).total)})'
              : 'Bill from ${doc.who}',
          iconName: 'Receipt',
          tone: AuditTone.blue,
        );
      }

      final t = postedElsewhere
          ? docGrandTotal(toSave)
          : docTotals(doc.lines).total;
      close();
      if (!context.mounted) return;
      if (postedElsewhere) {
        // Its ledger entry belongs to the purchase/cashbook; nothing posted.
        showFlipperMessage(
          context,
          context.flipperL10n.booksBillSaved,
          detail: '${doc.id} · ${doc.who} · $currency ${money(t)}',
          tone: FlipperMessageTone.success,
        );
      } else if (mode == 'draft') {
        showFlipperMessage(
          context,
          context.flipperL10n.booksDraftSaved,
          detail: '${doc.id} · ${doc.who}',
          tone: FlipperMessageTone.success,
        );
      } else if (isInvoice) {
        showFlipperMessage(
          context,
          context.flipperL10n.booksInvoiceSentPosted,
          detail: '${doc.id} → ${doc.who} · $currency ${money(t)}',
          tone: FlipperMessageTone.success,
        );
      } else {
        showFlipperMessage(
          context,
          context.flipperL10n.booksBillRecordedPosted,
          detail: '${doc.id} · ${doc.who} · $currency ${money(t)}',
          tone: FlipperMessageTone.success,
        );
      }
    }

    Future<void> markPaid(AccountingDocument doc) async {
      final businessId = ref.read(accountingBusinessIdProvider);
      if (businessId.isEmpty) return;
      // Ditto bills already updated their own paid/balance/status from the
      // payment record; overwriting the status here would hide a balance
      // still owed after a part payment.
      final paymentTracked =
          !isInvoice &&
          doc.uuid != null &&
          ref.read(accountingBackendStrategyProvider) ==
              AccountingBackendStrategy.ditto;
      if (paymentTracked) {
        close();
        return;
      }
      await repo.upsertDocument(
        businessId: businessId,
        kind: ui.kind,
        doc: doc.copyWith(status: DocStatus.paid),
      );
      close();
      if (!context.mounted) return;
      showFlipperMessage(
        context,
        context.flipperL10n.booksPaymentRecorded,
        detail: doc.id,
        tone: FlipperMessageTone.success,
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (ui.editing != null || ui.editingNew)
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            child: DocEditorPanel(
              kind: ui.kind,
              doc: ui.editing,
              newId: nextDocumentId(ui.kind, docs),
              initialWho: ui.initialWho,
              onClose: close,
              onSaved: saveDoc,
            ),
          ),
        if (ui.paying != null)
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            child: PaymentModalPanel(
              kind: ui.kind,
              doc: ui.paying!,
              onClose: close,
              onPaid: markPaid,
            ),
          ),
        if (ui.preview != null)
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            child: DocPreviewPanel(
              kind: ui.kind,
              doc: ui.preview!,
              onClose: close,
              onEdit: () =>
                  open(BillingUiState(kind: ui.kind, editing: ui.preview)),
              onPay: () =>
                  open(BillingUiState(kind: ui.kind, paying: ui.preview)),
            ),
          ),
      ],
    );
  }
}

class AccountingInvoicesView extends ConsumerWidget {
  const AccountingInvoicesView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AccountingDocListView(kind: DocKind.invoice);
  }
}

class AccountingBillsView extends ConsumerWidget {
  const AccountingBillsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AccountingDocListView(kind: DocKind.bill);
  }
}

class AccountingDocListView extends ConsumerStatefulWidget {
  const AccountingDocListView({super.key, required this.kind});

  final DocKind kind;

  @override
  ConsumerState<AccountingDocListView> createState() =>
      _AccountingDocListViewState();
}

class _AccountingDocListViewState extends ConsumerState<AccountingDocListView> {
  /// Rows shown; grows a page per "Show more" tap (see [AccountingShowMore]).
  int _shown = kAccountingTablePageSize;

  /// Column the table is sorted by; null keeps the order the data came in.
  DocSortColumn? _sortColumn;
  bool _sortAscending = true;

  /// Typed table search, lower-cased. Debounced; see [_onQueryChanged].
  String _query = '';
  final _queryController = TextEditingController();
  Timer? _queryTimer;

  /// Number (lower-cased) a far search result narrowed the table to; the
  /// search box shows it, and typing there drops it. See [_takeFocus].
  String? _pinnedId;

  /// Row a search result asked us to show (`uuid ?? id`), tinted for a moment.
  String? _highlightKey;
  Timer? _highlightTimer;
  final _highlightRowKey = GlobalKey();

  static const _highlightFor = Duration(seconds: 3);

  /// Furthest row index a search result widens the page to.
  static const _revealReach = 2 * kAccountingTablePageSize;

  bool get _isInvoice => widget.kind == DocKind.invoice;

  AccountingSearchKind get _focusKind =>
      _isInvoice ? AccountingSearchKind.invoice : AccountingSearchKind.bill;

  List<AccountingDocument> get _docs => _isInvoice
      ? ref.watch(accountingInvoicesProvider)
      : ref.watch(accountingBillsProvider);

  AccountingDocumentsRepository get _repo =>
      ref.read(accountingDocumentsRepositoryProvider);

  void _openBilling(BillingUiState state) {
    ref.read(billingUiProvider.notifier).state = state;
  }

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
    _queryTimer?.cancel();
    _highlightTimer?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String text) {
    _queryTimer?.cancel();
    _queryTimer = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      setState(() {
        _pinnedId = null;
        _query = text.trim().toLowerCase();
        _shown = kAccountingTablePageSize;
      });
    });
  }

  /// Shows the row a search result asked for: clears whatever hides it,
  /// scrolls to it, tints it for a moment and opens its preview.
  ///
  /// The table builds every row it shows in one frame, and a business can
  /// hold thousands of documents. So a match within the first two pages
  /// widens the page to it; one further down narrows the table to its number
  /// (the match and any namesakes) instead of building every row above it.
  void _takeFocus(AccountingFocus? focus) {
    if (focus == null || focus.kind != _focusKind) return;
    ref.read(accountingFocusProvider.notifier).state = null;

    final docs = _isInvoice
        ? ref.read(accountingInvoicesProvider)
        : ref.read(accountingBillsProvider);
    final target = docs.where((d) => (d.uuid ?? d.id) == focus.key).firstOrNull;
    if (target == null) return;

    // Where it sits once the tab and search are cleared.
    final sortColumn = _sortColumn;
    final ordered = sortColumn == null
        ? docs
        : sortDocuments(docs, sortColumn, ascending: _sortAscending);
    final at = ordered.indexWhere((d) => (d.uuid ?? d.id) == focus.key);
    final pin = at >= _shown && at >= _revealReach;

    _queryTimer?.cancel();
    if (pin) {
      _queryController.text = target.id;
    } else {
      _queryController.clear();
    }
    ref.read(docTabFilterProvider.notifier).state = DocTabFilter.all;
    _highlightTimer?.cancel();
    setState(() {
      _query = '';
      _highlightKey = focus.key;
      if (pin) {
        _pinnedId = target.id.toLowerCase();
        _shown = kAccountingTablePageSize;
      } else {
        _pinnedId = null;
        if (at >= _shown) {
          _shown =
              (at ~/ kAccountingTablePageSize + 1) * kAccountingTablePageSize;
        }
      }
    });
    _highlightTimer = Timer(_highlightFor, () {
      if (mounted) setState(() => _highlightKey = null);
    });
    _openBilling(BillingUiState(kind: widget.kind, preview: target));
    // Scroll to it once it is built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final rowContext = _highlightRowKey.currentContext;
      if (mounted && rowContext != null) {
        Scrollable.ensureVisible(
          rowContext,
          alignment: 0.3,
          duration: const Duration(milliseconds: 250),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AccountingFocus?>(accountingFocusProvider, (_, next) {
      _takeFocus(next);
    });
    ref.listen<PendingDocEditor?>(pendingDocEditorProvider, (prev, next) {
      if (next == null || next.kind != widget.kind) return;
      _openBilling(
        BillingUiState(
          kind: widget.kind,
          editingNew: true,
          initialWho: next.who,
        ),
      );
      ref.read(pendingDocEditorProvider.notifier).state = null;
    });
    final tab = ref.watch(docTabFilterProvider);
    final currency = ref.watch(accountingCurrencyProvider);
    // Typed search first, so the chip counts describe what the search found.
    final pinnedId = _pinnedId;
    final searched = pinnedId != null
        ? _docs.where((d) => d.id.toLowerCase() == pinnedId).toList()
        : _query.isEmpty
        ? _docs
        : _docs.where((d) => docMatchesQuery(d, _query)).toList();
    final counts = docTabCounts(searched);
    var list = searched.where((d) => docMatchesTab(d, tab)).toList();
    final sortColumn = _sortColumn;
    if (sortColumn != null) {
      list = sortDocuments(list, sortColumn, ascending: _sortAscending);
    }

    final highlightKey = _highlightKey;

    final outstanding = _docs
        .where(docIsOpen)
        .fold<int>(0, (s, d) => s + docBalance(d));
    final overdue = _docs
        .where((d) => docIsOpen(d) && d.status == DocStatus.overdue)
        .fold<int>(0, (s, d) => s + docBalance(d));
    final draftCount = _docs.where((d) => d.status == DocStatus.draft).length;
    final l10n = context.flipperL10n;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingPageHeader(
            eyebrow: _isInvoice ? l10n.sales : l10n.purchases,
            title: _isInvoice ? l10n.invoices : l10n.booksBills,
            subtitle: _isInvoice
                ? l10n.booksInvoicesSubtitle(currency)
                : l10n.booksBillsSubtitle(currency),
            actions: [
              PopupMenuButton<String>(
                offset: const Offset(0, 40),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'xlsx',
                    child: Text(l10n.booksExcelWorkbook),
                  ),
                  PopupMenuItem(
                    value: 'pdf',
                    child: Text(l10n.booksPdfSummary),
                  ),
                ],
                onSelected: (v) => showFlipperMessage(
                  context,
                  v == 'xlsx'
                      ? l10n.booksExportingExcel
                      : l10n.booksGeneratingPdf,
                  detail: _isInvoice
                      ? l10n.booksInvoicesCount(_docs.length)
                      : l10n.booksBillsCount(_docs.length),
                  icon: Icons.download_outlined,
                ),
                child: AccountingButton(
                  label: l10n.booksExport,
                  icon: Icons.download_outlined,
                ),
              ),
              AccountingButton(
                label: _isInvoice ? l10n.booksNewInvoice : l10n.booksNewBill,
                icon: Icons.add,
                primary: true,
                onPressed: () => _openBilling(
                  BillingUiState(kind: widget.kind, editingNew: true),
                ),
              ),
            ],
          ),
          AccountingKpiGrid(
            maxColumns: 3,
            children: [
              AccountingKpiCard(
                label: _isInvoice
                    ? l10n.booksOutstandingLabel
                    : l10n.booksOwedToSuppliers,
                value: outstanding,
                icon: AccIcon.receipt,
                tone: KpiTone.blue,
              ),
              AccountingKpiCard(
                label: l10n.booksStatusOverdue,
                value: overdue,
                icon: AccIcon.clock,
                tone: KpiTone.red,
              ),
              AccountingKpiCard(
                label: l10n.booksDrafts,
                value: draftCount,
                icon: AccIcon.receipt,
                tone: KpiTone.amber,
                currencyPrefix: false,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 6,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final f in DocTabFilter.values)
                ChoiceChip(
                  label: Text(
                    '${_tabLabel(f)} (${counts[f]})',
                    style: AccountingTokens.sans(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: tab == f
                          ? AccountingTokens.accent
                          : AccountingTokens.ink2,
                    ),
                  ),
                  selected: tab == f,
                  onSelected: (_) {
                    ref.read(docTabFilterProvider.notifier).state = f;
                    setState(() => _shown = kAccountingTablePageSize);
                  },
                  selectedColor: AccountingTokens.accentTint,
                  backgroundColor: AccountingTokens.surface,
                  side: BorderSide(
                    color: tab == f
                        ? AccountingTokens.accent
                        : AccountingTokens.line,
                  ),
                ),
              const SizedBox(width: 10),
              AccountingInlineSearch(
                controller: _queryController,
                hintText: _isInvoice
                    ? l10n.booksSearchCustomers
                    : l10n.booksSearchSuppliers,
                onChanged: _onQueryChanged,
              ),
            ],
          ),
          const SizedBox(height: 16),
          AccountingCard(
            child: list.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(
                      child: Text(
                        _docs.isEmpty
                            ? (_isInvoice
                                  ? l10n.booksNoInvoicesYet
                                  : l10n.booksNoBillsYet)
                            : (_isInvoice
                                  ? l10n.booksNoInvoicesInTab(_tabLabel(tab))
                                  : l10n.booksNoBillsInTab(_tabLabel(tab))),
                        style: AccountingTokens.sans(
                          color: AccountingTokens.ink3,
                        ),
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowHeight: 44,
                      dataRowMinHeight: 48,
                      sortColumnIndex: sortColumn?.index,
                      sortAscending: _sortAscending,
                      columns: [
                        DataColumn(
                          label: Text(
                            _isInvoice ? l10n.invoice : l10n.booksBill,
                          ),
                          onSort: _onSort,
                        ),
                        DataColumn(
                          label: Text(
                            _isInvoice ? l10n.customer : l10n.booksSupplier,
                          ),
                          onSort: _onSort,
                        ),
                        DataColumn(
                          label: Text(l10n.sortCompactDate),
                          onSort: _onSort,
                        ),
                        DataColumn(label: Text(l10n.booksDue), onSort: _onSort),
                        DataColumn(
                          label: Text(l10n.booksStatus),
                          onSort: _onSort,
                        ),
                        DataColumn(
                          label: Text(l10n.amount),
                          numeric: true,
                          onSort: _onSort,
                        ),
                        const DataColumn(label: Text('')),
                      ],
                      rows: [
                        for (final d in list.take(_shown))
                          DataRow(
                            color: (d.uuid ?? d.id) == highlightKey
                                ? const WidgetStatePropertyAll(
                                    AccountingTokens.accentTint,
                                  )
                                : null,
                            onSelectChanged: (_) => _openBilling(
                              BillingUiState(kind: widget.kind, preview: d),
                            ),
                            cells: [
                              DataCell(
                                KeyedSubtree(
                                  key: (d.uuid ?? d.id) == highlightKey
                                      ? _highlightRowKey
                                      : null,
                                  child: Text(
                                    d.id,
                                    style: AccountingTokens.mono(),
                                  ),
                                ),
                              ),
                              DataCell(Text(d.who)),
                              DataCell(
                                Text(
                                  d.date,
                                  style: AccountingTokens.sans(
                                    color: AccountingTokens.ink3,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  d.due,
                                  style: AccountingTokens.sans(
                                    color: AccountingTokens.ink3,
                                  ),
                                ),
                              ),
                              DataCell(DocStatusPill(status: d.status)),
                              DataCell(
                                Text(
                                  money(docGrandTotal(d)),
                                  style: AccountingTokens.mono(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              DataCell(
                                PopupMenuButton<String>(
                                  onSelected: (action) =>
                                      _onRowAction(action, d),
                                  itemBuilder: (context) => [
                                    PopupMenuItem(
                                      value: 'preview',
                                      child: Text(l10n.booksOpenPreview),
                                    ),
                                    PopupMenuItem(
                                      value: 'edit',
                                      child: Text(l10n.edit),
                                    ),
                                    if (_isInvoice
                                        ? d.status != DocStatus.paid
                                        : billCanBePaid(d))
                                      PopupMenuItem(
                                        value: 'pay',
                                        child: Text(
                                          _isInvoice
                                              ? l10n.booksRecordPayment
                                              : l10n.booksPayThisBill,
                                        ),
                                      ),
                                    if (_isInvoice &&
                                        d.status != DocStatus.paid)
                                      PopupMenuItem(
                                        value: 'remind',
                                        child: Text(l10n.booksSendReminder),
                                      ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: Text(l10n.delete),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
          ),
          if (list.length > _shown)
            AccountingShowMore(
              remaining: list.length - _shown,
              onPressed: () =>
                  setState(() => _shown += kAccountingTablePageSize),
            ),
        ],
      ),
    );
  }

  /// Column headers map to [DocSortColumn] by position (the last, menu column
  /// has no sort).
  void _onSort(int columnIndex, bool ascending) {
    setState(() {
      _sortColumn = DocSortColumn.values[columnIndex];
      _sortAscending = ascending;
    });
  }

  String _tabLabel(DocTabFilter f) => switch (f) {
    DocTabFilter.all => context.flipperL10n.booksFilterAll,
    DocTabFilter.draft => context.flipperL10n.booksDraft,
    DocTabFilter.sent => context.flipperL10n.booksStatusSent,
    DocTabFilter.overdue => context.flipperL10n.booksStatusOverdue,
    DocTabFilter.paid => context.flipperL10n.booksStatusPaid,
  };

  void _onRowAction(String action, AccountingDocument d) {
    switch (action) {
      case 'preview':
        _openBilling(BillingUiState(kind: widget.kind, preview: d));
      case 'edit':
        _openBilling(BillingUiState(kind: widget.kind, editing: d));
      case 'pay':
        _openBilling(BillingUiState(kind: widget.kind, paying: d));
      case 'remind':
        showFlipperMessage(
          context,
          context.flipperL10n.booksReminderSent,
          detail: '${d.who} · ${d.id}',
          tone: FlipperMessageTone.success,
        );
      case 'delete':
        _deleteDoc(d);
    }
  }

  Future<void> _deleteDoc(AccountingDocument doc) async {
    final businessId = ref.read(accountingBusinessIdProvider);
    if (businessId.isEmpty) return;
    await _repo.deleteDocument(
      businessId: businessId,
      kind: widget.kind,
      docNumber: doc.id,
      docId: doc.uuid,
    );
    if (!mounted) return;
    showFlipperMessage(
      context,
      context.flipperL10n.booksDeleted,
      detail: doc.id,
      tone: FlipperMessageTone.success,
    );
  }
}
