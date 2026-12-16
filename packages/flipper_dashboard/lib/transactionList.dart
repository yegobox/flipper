import 'package:flipper_dashboard/export/export_report_transactions.dart';
import 'package:flipper_dashboard/data_view_reports/DataView.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/DateCoreWidget.dart';
import 'package:flipper_dashboard/features/transaction_reports/transaction_report_density.dart';
import 'package:flipper_dashboard/providers/transaction_report_chart_provider.dart';
import 'package:flipper_dashboard/providers/transaction_report_business_cashiers_provider.dart';
import 'package:flipper_dashboard/providers/transaction_report_filters_provider.dart';
import 'package:flipper_models/providers/date_range_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:syncfusion_flutter_datagrid/datagrid.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:intl/intl.dart';
import 'package:flipper_dashboard/transaction_report_cashier_profile.dart';
import 'package:flipper_dashboard/widgets/sales_by_cashier_chart.dart';
import 'package:flipper_dashboard/widgets/transaction_report_kpi_strip.dart';
import 'package:flipper_dashboard/export/report_service.dart';
import 'package:flipper_dashboard/export/sale_report.dart';
import 'package:flipper_dashboard/export/plu_report.dart';

class TransactionList extends StatefulHookConsumerWidget {
  TransactionList({
    Key? key,
    this.showDetailedReport = true,
    this.hideHeader = false,
    this.showSearch = true,
  }) : super(key: key);

  final bool showDetailedReport;
  final bool hideHeader;
  final bool showSearch;

  @override
  TransactionListState createState() => TransactionListState();
}

/// Primary actions / selection (shared Transaction Reports mock).
const Color _kReportPrimary = Color(0xFF2563EB);

BoxDecoration _reportChromeCardDecoration() {
  return BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: const Color(0xFFE5E7EB)),
    boxShadow: [
      const BoxShadow(
        color: Color(0x08000000),
        blurRadius: 10,
        offset: Offset(0, 4),
      ),
    ],
  );
}

class TransactionListState extends ConsumerState<TransactionList>
    with WidgetsBindingObserver, DateCoreWidget {
  // Use a late initialized key to ensure it's created fresh when needed
  late GlobalKey<SfDataGridState> workBookKey;
  late GlobalKey<DataViewState> dataViewKey;
  final TextEditingController _searchController = TextEditingController();
  bool _isExporting = false;
  bool _isZReportLoading = false;
  bool _isXReportLoading = false;
  bool _isSaleReportLoading = false;
  bool _isPluReportLoading = false;
  bool _isRefreshing = false;

  /// Sizing for the height this report actually gets. Recomputed at the top of
  /// every layout pass in [_buildReportScaffold] (before any child is built),
  /// so the whole chrome + grid agree on one density. Small Windows laptops
  /// land on [ReportDensity.compact], large desktops keep the original sizes.
  ReportMetrics _metrics = ReportMetrics.comfortable;

  @override
  void initState() {
    super.initState();
    // Initialize the keys
    workBookKey = GlobalKey<SfDataGridState>();
    dataViewKey = GlobalKey<DataViewState>();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _dateRangeChanged(DateRangeModel? prev, DateRangeModel next) {
    if (prev == null) return false;
    return prev.startDate != next.startDate || prev.endDate != next.endDate;
  }

  static final DateFormat _rangeFmt = DateFormat('dd/MM/yyyy');

  String _formatRange(DateTime? startDate, DateTime? endDate) {
    if (startDate == null || endDate == null) {
      return context.flipperL10n.txListSelectDateRange;
    }
    return '${_rangeFmt.format(startDate)} — ${_rangeFmt.format(endDate)}';
  }

  // Export using the already-mounted DataView on screen
  Future<void> _exportAllData() async {
    print('🔵 EXPORT BUTTON: _exportAllData called');
    final dateRange = ref.read(dateRangeProvider);
    final startDate = dateRange.startDate;
    final endDate = dateRange.endDate;

    if (startDate == null || endDate == null) {
      print('🔴 EXPORT BUTTON: No date range selected');
      if (mounted) {
        showWarningNotification(
          context,
          context.flipperL10n.txListSelectDateRangeFirst,
        );
      }
      return;
    }

    print('🔵 EXPORT BUTTON: Date range selected, checking dataViewKey...');
    print(
      '🔵 EXPORT BUTTON: dataViewKey.currentState = ${dataViewKey.currentState}',
    );

    try {
      if (dataViewKey.currentState == null) {
        // DataView not yet mounted (e.g. no data / still loading)
        print('🔴 EXPORT BUTTON: DataView not mounted');
        if (mounted) {
          showWarningNotification(
            context,
            context.flipperL10n.txListNoDataToExport,
          );
        }
        return;
      }
      // Call triggerExport directly on the already-mounted DataView.
      // This avoids creating a second overlay widget (which would open new
      // Ditto live queries and slow the export down).
      print('🔵 EXPORT BUTTON: Calling triggerExport...');

      // Delay so the UI has time to show the loading spinner state
      await Future.delayed(const Duration(milliseconds: 100));

      final forceRealData = !(ProxyService.box.enableDebug() ?? false);
      final snapAsync = ref.read(
        filteredTransactionReportSnapshotProvider(forceRealData),
      );
      final snap = snapAsync.asData?.value;
      if (snap == null) {
        if (mounted) {
          showWarningNotification(
            context,
            context.flipperL10n.txListReportStillLoading,
          );
        }
        return;
      }

      await dataViewKey.currentState!.triggerExport(
        headerTitle: context.flipperL10n.exportDataSheetReport,
      );
      print('🔵 EXPORT BUTTON: triggerExport completed');
    } catch (e) {
      print('🔴 EXPORT BUTTON: Error caught: $e');
      // No counted sale to list (only training, say): not a failure.
      if (mounted && isNoLineItemsToExport(e)) {
        showWarningNotification(
          context,
          context.flipperL10n.transactionsNoLineItemsToExport,
        );
      } else if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.txListExportFailed(e.toString()),
          duration: const Duration(seconds: 5),
        );
      }
    }
  }

  /// Drops the cached report data and re-reads it, so the grid picks up
  /// whatever has since arrived from a connected mesh peer or the remote.
  Future<void> _refreshReportData() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);

    final forceRealData = !(ProxyService.box.enableDebug() ?? false);
    try {
      ref.invalidate(transactionItemListProvider);
      ref.invalidate(transactionReportBusinessCashiersProvider);
      ref.invalidate(transactionReportChartSnapshotProvider(forceRealData));
      ref.invalidate(transactionListProvider(forceRealData: forceRealData));
      ref.invalidate(
        transactionReportSnapshotProvider(forceRealData: forceRealData),
      );
      // Wait for the fresh read so the spinner reflects the actual fetch.
      await ref.read(
        transactionReportSnapshotProvider(forceRealData: forceRealData).future,
      );
    } catch (e) {
      // The grid renders its own error state; just surface it once here.
      if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.txListRefreshFailed(e.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  /// Shared wrapper for the Z / X / Sale / PLU report actions: toggles the
  /// given loading flag, runs the generator, and surfaces any failure.
  /// Mirrors the wiring DataView's ReportActionsRow used before the redesign.
  Future<void> _runReport({
    required void Function(bool) setLoading,
    required Future<void> Function() run,
  }) async {
    setLoading(true);
    try {
      await run();
    } catch (e) {
      if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.txListReportFailed(e.toString()),
          duration: const Duration(seconds: 5),
        );
      }
    } finally {
      if (mounted) setLoading(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final forceRealData = !(ProxyService.box.enableDebug() ?? false);

    ref.listen<DateRangeModel>(dateRangeProvider, (previous, next) {
      if (_dateRangeChanged(previous, next)) {
        ref.read(transactionReportPageIndexProvider.notifier).reset();
      }
    });

    ref.listen<int>(rowsPerPageProvider, (previous, next) {
      if (previous != null && previous != next) {
        ref.read(transactionReportPageIndexProvider.notifier).reset();
      }
    });

    final dateRange = ref.watch(dateRangeProvider);
    final startDate = dateRange.startDate;
    final endDate = dateRange.endDate;

    final showDetailed = ref.watch(toggleBooleanValueProvider);
    final rowsPerPage = ref.watch(rowsPerPageProvider);
    final filters = ref.watch(transactionReportFiltersProvider);

    final baseSnapAsync = ref.watch(
      transactionReportSnapshotProvider(forceRealData: forceRealData),
    );

    final filteredSnapAsync = ref.watch(
      filteredTransactionReportSnapshotProvider(forceRealData),
    );

    final transactions = filteredSnapAsync.asData?.value.transactions;
    final paymentSumsForGrid =
        filteredSnapAsync.asData?.value.paymentSumsByTransactionId;

    final AsyncValue<List<TransactionItem>> itemsAsync = ref.watch(
      filteredTransactionItemListProvider(forceRealData),
    );
    final transactionItems = itemsAsync.asData?.value;

    final AsyncValue<List<dynamic>> dataProviderRaw = switch (showDetailed) {
      true => switch (itemsAsync) {
        AsyncData(:final value) when value.isNotEmpty =>
          AsyncValue<List<dynamic>>.data(value.cast<dynamic>()),
        AsyncData(:final value) when (transactions?.isNotEmpty ?? false) =>
          const AsyncValue<List<dynamic>>.loading(),
        AsyncData(:final value) => AsyncValue<List<dynamic>>.data(
          value.cast<dynamic>(),
        ),
        AsyncError(:final error, :final stackTrace) =>
          AsyncValue<List<dynamic>>.error(error, stackTrace),
        _ => const AsyncValue<List<dynamic>>.loading(),
      },
      false => switch (filteredSnapAsync) {
        AsyncData(:final value) => AsyncValue<List<dynamic>>.data(
          value.transactions.cast<dynamic>(),
        ),
        AsyncError(:final error, :final stackTrace) =>
          AsyncValue<List<dynamic>>.error(error, stackTrace),
        _ => const AsyncValue<List<dynamic>>.loading(),
      },
    };

    final dataProvider = dataProviderRaw;

    final cashiersAsync = ref.watch(transactionReportBusinessCashiersProvider);
    final businessCashiers =
        cashiersAsync.asData?.value ??
        const <TransactionReportCashierProfile>[];
    final cashierDirectory = businessCashiers.isEmpty
        ? null
        : {for (final p in businessCashiers) p.userId: p};

    final baseTransactions =
        baseSnapAsync.asData?.value.transactions ?? const <ITransaction>[];
    final totalRows = filteredSnapAsync.asData?.value.totalRowCount ?? 0;
    final pageIdx = ref.watch(transactionReportPageIndexProvider);

    return _buildReportScaffold(
      context,
      startDate,
      endDate,
      showDetailed,
      rowsPerPage,
      dataProvider,
      transactions,
      transactionItems,
      paymentSumsForGrid,
      filters: filters,
      baseTransactions: baseTransactions,
      businessCashiers: businessCashiers,
      cashierDirectory: cashierDirectory,
      cashiersLoading: cashiersAsync.isLoading,
      totalRows: totalRows,
      pageIndex: pageIdx,
    );
  }

  Widget _buildReportScaffold(
    BuildContext context,
    DateTime? startDate,
    DateTime? endDate,
    bool showDetailed,
    int rowsPerPage,
    AsyncValue<List<dynamic>> dataProvider,
    List<ITransaction>? transactions,
    List<TransactionItem>? transactionItems,
    Map<String, TransactionPaymentSums>? paymentSumsForGrid, {
    required TransactionReportFilters filters,
    required List<ITransaction> baseTransactions,
    required List<TransactionReportCashierProfile> businessCashiers,
    required Map<String, TransactionReportCashierProfile>? cashierDirectory,
    required bool cashiersLoading,
    required int totalRows,
    required int pageIndex,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth > 900;
        final horizontalPadding = isDesktop ? 24.0 : 12.0;

        // Must run before any child builder below reads [_metrics].
        final metrics = ReportMetrics.forViewport(
          context,
          availableHeight: constraints.maxHeight,
        );
        _metrics = metrics;

        return Container(
          decoration: const BoxDecoration(color: Color(0xFFF2F4F7)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: metrics.pageVerticalPadding,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!widget.hideHeader) ...[
                  _buildTopHeader(context, startDate, endDate, isDesktop),
                  SizedBox(height: metrics.sectionGap),
                  TransactionReportKpiStrip(
                    showDetailed: showDetailed,
                    metrics: metrics,
                  ),
                  SizedBox(height: metrics.sectionGap),
                  Container(
                    decoration: _reportChromeCardDecoration(),
                    padding: EdgeInsets.symmetric(
                      horizontal: metrics.cardHorizontalPadding,
                      vertical: metrics.cardVerticalPadding,
                    ),
                    child: _buildFiltersRow(
                      showDetailed,
                      isDesktop,
                      filters,
                      baseTransactions,
                    ),
                  ),
                  SizedBox(height: metrics.tightGap),
                  Container(
                    decoration: _reportChromeCardDecoration(),
                    padding: EdgeInsets.symmetric(
                      horizontal: metrics.cardHorizontalPadding,
                      vertical: metrics.cardVerticalPadding,
                    ),
                    child: _buildCashierChipsRow(
                      isDesktop,
                      baseTransactions,
                      filters,
                      businessCashiers: businessCashiers,
                      loading: cashiersLoading,
                    ),
                  ),
                  SizedBox(height: metrics.tightGap),
                ],
                if (widget.showSearch && widget.hideHeader) ...[
                  _buildSearchAndActions(isDesktop, filters),
                  SizedBox(height: metrics.sectionGap),
                ],
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE5E7EB)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        Expanded(
                          child: _buildContent(
                            dataProvider,
                            transactions,
                            transactionItems,
                            paymentSumsForGrid,
                            startDate,
                            endDate,
                            showDetailed,
                            filters,
                            totalRows: totalRows,
                            pageIndex: pageIndex,
                            rowsPerPage: rowsPerPage,
                            cashierDirectory: cashierDirectory,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopHeader(
    BuildContext context,
    DateTime? startDate,
    DateTime? endDate,
    bool isDesktop,
  ) {
    final rangeText = _formatRange(startDate, endDate);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_metrics.headerTopSpacing > 0)
                SizedBox(height: _metrics.headerTopSpacing),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: _metrics.datePillVerticalPadding,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.calendar_month_outlined,
                      size: _metrics.isCompact ? 16 : 18,
                      color: Colors.grey.shade700,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        rangeText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.grey.shade800,
                          fontSize: _metrics.dateFontSize,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: _metrics.tightGap),
        _buildActionButton(
          icon: Icons.file_download_outlined,
          tooltip: context.flipperL10n.importPurchasePageExport,
          onTap: () async {
            setState(() => _isExporting = true);
            try {
              await _exportAllData();
            } finally {
              if (mounted) setState(() => _isExporting = false);
            }
          },
          isLoading: _isExporting,
        ),
        SizedBox(width: _metrics.tightGap),
        Container(
          width: 1,
          height: _metrics.isCompact ? 22 : 28,
          color: const Color(0xFFE5E7EB),
        ),
        SizedBox(width: _metrics.tightGap),
        ..._buildReportButtons(startDate, endDate),
        SizedBox(width: _metrics.tightGap),
        FilledButton.icon(
          onPressed: handleDateTimePicker,
          icon: Icon(
            Icons.date_range_outlined,
            size: _metrics.isCompact ? 16 : 18,
          ),
          label: Text(context.flipperL10n.txListChangeDate),
          style: FilledButton.styleFrom(
            backgroundColor: _kReportPrimary,
            foregroundColor: Colors.white,
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: _metrics.primaryButtonVerticalPadding,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ],
    );
  }

  /// Z / X / Sale / PLU report actions, reusing the same generators the old
  /// DataView ReportActionsRow wired up. X covers from the last Z reading to
  /// now (no date range needed); the others use the selected range.
  List<Widget> _buildReportButtons(DateTime? startDate, DateTime? endDate) {
    void warnNoRange() {
      if (mounted) {
        showWarningNotification(
          context,
          context.flipperL10n.txListSelectDateRangeFirst,
        );
      }
    }

    return [
      _buildActionButton(
        icon: Icons.assessment_outlined,
        tooltip: context.flipperL10n.txListZReport,
        isLoading: _isZReportLoading,
        onTap: () => _runReport(
          setLoading: (v) => setState(() => _isZReportLoading = v),
          run: () async {
            if (endDate == null) {
              warnNoRange();
              return;
            }
            await ReportService().generateReport(
              reportType: 'Z',
              startDate: startDate,
              endDate: endDate,
            );
          },
        ),
      ),
      const SizedBox(width: 8),
      _buildActionButton(
        icon: Icons.receipt_long_outlined,
        tooltip: context.flipperL10n.txListXReport,
        isLoading: _isXReportLoading,
        onTap: () => _runReport(
          setLoading: (v) => setState(() => _isXReportLoading = v),
          run: () => ReportService().generateReport(reportType: 'X'),
        ),
      ),
      const SizedBox(width: 8),
      _buildActionButton(
        icon: Icons.analytics_outlined,
        tooltip: context.flipperL10n.txListSaleReport,
        isLoading: _isSaleReportLoading,
        onTap: () => _runReport(
          setLoading: (v) => setState(() => _isSaleReportLoading = v),
          run: () async {
            if (startDate == null || endDate == null) {
              warnNoRange();
              return;
            }
            await SaleReport().generateSaleReport(
              startDate: startDate,
              endDate: endDate,
            );
          },
        ),
      ),
      const SizedBox(width: 8),
      _buildActionButton(
        icon: Icons.list_alt_rounded,
        tooltip: context.flipperL10n.txListPluReport,
        isLoading: _isPluReportLoading,
        onTap: () => _runReport(
          setLoading: (v) => setState(() => _isPluReportLoading = v),
          run: () async {
            if (startDate == null || endDate == null) {
              warnNoRange();
              return;
            }
            await PLUReport().generatePLUReport(
              startDate: startDate,
              endDate: endDate,
            );
          },
        ),
      ),
    ];
  }

  Widget _buildFiltersRow(
    bool showDetailed,
    bool isDesktop,
    TransactionReportFilters filters,
    List<ITransaction>? baseTransactions,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: _buildSearchAndActions(
                  isDesktop,
                  filters,
                  embeddedInToolbar: true,
                ),
              ),
              const SizedBox(width: 12),
              _buildDropdownFilter(
                label: context.flipperL10n.txListAllStatuses,
                value: (filters.status == null || filters.status!.isEmpty)
                    ? null
                    : filters.status,
                options: () {
                  final txs = baseTransactions ?? const <ITransaction>[];
                  final set =
                      txs
                          .map((t) => t.status)
                          .whereType<String>()
                          .where((s) => s.isNotEmpty)
                          .toSet()
                          .toList()
                        ..sort();
                  return set;
                }(),
                onChanged: (v) => ref
                    .read(transactionReportFiltersProvider.notifier)
                    .setStatus(v),
              ),
              const SizedBox(width: 12),
              _buildDropdownFilter(
                label: context.flipperL10n.txListAllTypes,
                value:
                    (filters.transactionType == null ||
                        filters.transactionType!.isEmpty)
                    ? null
                    : filters.transactionType,
                options: () {
                  final txs = baseTransactions ?? const <ITransaction>[];
                  final set =
                      txs
                          .map((t) => t.receiptType)
                          .whereType<String>()
                          .where((s) => s.isNotEmpty)
                          .toSet()
                          .toList()
                        ..sort();
                  return set;
                }(),
                onChanged: (v) => ref
                    .read(transactionReportFiltersProvider.notifier)
                    .setTransactionType(v),
              ),
              const SizedBox(width: 12),
              _buildDropdownFilter<TransactionReportPaymentFilter>(
                label: context.flipperL10n.txListAllPayments,
                value: filters.payment == TransactionReportPaymentFilter.all
                    ? null
                    : filters.payment,
                options: const [
                  TransactionReportPaymentFilter.byHand,
                  TransactionReportPaymentFilter.credit,
                ],
                itemLabel: (p) => p == TransactionReportPaymentFilter.byHand
                    ? context.flipperL10n.txListByHand
                    : context.flipperL10n.credit,
                onChanged: (v) => ref
                    .read(transactionReportFiltersProvider.notifier)
                    .setPayment(v ?? TransactionReportPaymentFilter.all),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _buildReportTypeSwitch(showDetailed),
        const SizedBox(width: 10),
        _buildViewModeButtons(filters),
      ],
    );
  }

  Widget _buildViewModeButtons(TransactionReportFilters filters) {
    Widget iconBtn(TransactionReportViewMode mode, IconData icon) {
      final selected = filters.viewMode == mode;
      return InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => ref
            .read(transactionReportFiltersProvider.notifier)
            .setViewMode(mode),
        child: Container(
          width: _metrics.viewModeButtonSize,
          height: _metrics.viewModeButtonSize,
          decoration: BoxDecoration(
            color: selected ? _kReportPrimary : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? _kReportPrimary : const Color(0xFFE5E7EB),
            ),
          ),
          child: Icon(
            icon,
            size: _metrics.isCompact ? 16 : 18,
            color: selected ? Colors.white : Colors.grey.shade600,
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        iconBtn(TransactionReportViewMode.chart, Icons.bar_chart_outlined),
        const SizedBox(width: 8),
        iconBtn(TransactionReportViewMode.table, Icons.table_rows_outlined),
      ],
    );
  }

  Widget _buildDropdownFilter<T>({
    required String label,
    required T? value,
    required List<T> options,
    required ValueChanged<T?> onChanged,
    String Function(T)? itemLabel,
  }) {
    final text = itemLabel ?? (T v) => v.toString();
    final labelStyle = TextStyle(fontSize: _metrics.isCompact ? 13 : 14);
    return SizedBox(
      width: _metrics.filterFieldWidth,
      child: DropdownButtonFormField<T>(
        isExpanded: true,
        value: value,
        style: labelStyle.copyWith(color: const Color(0xFF111827)),
        items: [
          DropdownMenuItem<T>(
            value: null,
            child: Text(label, overflow: TextOverflow.ellipsis),
          ),
          for (final opt in options)
            DropdownMenuItem<T>(
              value: opt,
              child: Text(text(opt), overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: onChanged,
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          contentPadding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: _metrics.filterFieldVerticalPadding,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: Colors.grey.shade200),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: Colors.grey.shade200),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchAndActions(
    bool isDesktop,
    TransactionReportFilters filters, {
    bool embeddedInToolbar = false,
  }) {
    final field = TextField(
      controller: _searchController,
      style: TextStyle(fontSize: _metrics.isCompact ? 13 : 14),
      decoration: InputDecoration(
        hintText: context.flipperL10n.txListSearchReceipt,
        hintStyle: TextStyle(
          color: Colors.grey[400],
          fontSize: _metrics.isCompact ? 13 : 14,
        ),
        prefixIcon: Icon(
          Icons.search_rounded,
          size: _metrics.isCompact ? 18 : 24,
          color: Colors.grey[400],
        ),
        suffixIcon: filters.receiptQuery.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: () {
                  _searchController.clear();
                  ref
                      .read(transactionReportFiltersProvider.notifier)
                      .clearReceiptQuery();
                },
              )
            : null,
        border: embeddedInToolbar
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              )
            : InputBorder.none,
        enabledBorder: embeddedInToolbar
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              )
            : InputBorder.none,
        focusedBorder: embeddedInToolbar
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(
                  color: _kReportPrimary,
                  width: 1.2,
                ),
              )
            : InputBorder.none,
        filled: embeddedInToolbar,
        fillColor: embeddedInToolbar ? const Color(0xFFF9FAFB) : null,
        contentPadding: EdgeInsets.symmetric(
          vertical: _metrics.filterFieldVerticalPadding + 2,
          horizontal: 4,
        ),
        isDense: true,
      ),
      onChanged: (value) => ref
          .read(transactionReportFiltersProvider.notifier)
          .setReceiptQuery(value),
    );

    if (embeddedInToolbar) {
      return Row(children: [Expanded(child: field)]);
    }

    return Row(
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey[200]!),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: field,
          ),
        ),
      ],
    );
  }

  /// Design-mock cashier chips: padded pill, soft fill when selected, no FilterChip overlap.
  Widget _reportCashierFilterChip({
    required bool selected,
    required String title,
    required String initials,
    required Color avatarBg,
    required VoidCallback onTap,
  }) {
    const radius = BorderRadius.all(Radius.circular(999));
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            padding: EdgeInsets.fromLTRB(
              4,
              _metrics.chipVerticalPadding,
              14,
              _metrics.chipVerticalPadding,
            ),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFFEFF6FF) : Colors.white,
              borderRadius: radius,
              border: Border.all(
                color: selected ? _kReportPrimary : const Color(0xFFD1D5DB),
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: _metrics.chipAvatarRadius,
                  backgroundColor: avatarBg,
                  child: Text(
                    initials,
                    style: TextStyle(
                      fontSize: _metrics.isCompact ? 8.5 : 9.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    fontSize: _metrics.chipFontSize,
                    color: const Color(0xFF111827),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCashierChipsRow(
    bool isDesktop,
    List<ITransaction>? transactions,
    TransactionReportFilters filters, {
    required List<TransactionReportCashierProfile> businessCashiers,
    required bool loading,
  }) {
    final allSelected =
        filters.cashierAgentId == null || filters.cashierAgentId!.isEmpty;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          context.flipperL10n.txListCashierHeading,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: Colors.grey.shade600,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Wrap(
              spacing: _metrics.isCompact ? 8 : 10,
              runSpacing: _metrics.isCompact ? 8 : 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _reportCashierFilterChip(
                  selected: allSelected,
                  title: context.flipperL10n.txListAll,
                  initials: 'AL',
                  avatarBg: _kReportPrimary,
                  onTap: () => ref
                      .read(transactionReportFiltersProvider.notifier)
                      .setCashierAgentId(null),
                ),
                for (final c in businessCashiers)
                  _reportCashierFilterChip(
                    selected: filters.cashierAgentId == c.userId,
                    title: c.displayName,
                    initials: c.initials,
                    avatarBg: c.avatarColor,
                    onTap: () => ref
                        .read(transactionReportFiltersProvider.notifier)
                        .setCashierAgentId(c.userId),
                  ),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: context.flipperL10n.txListRefreshTooltip,
          child: Material(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: _isRefreshing ? null : _refreshReportData,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: _metrics.isCompact ? 8 : 10,
                  vertical: _metrics.isCompact ? 5 : 6,
                ),
                decoration: BoxDecoration(
                  border: Border.all(color: const Color(0xFFD1D5DB)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: _isRefreshing
                          ? const CircularProgressIndicator(strokeWidth: 2)
                          : Icon(
                              Icons.refresh_rounded,
                              size: 16,
                              color: Colors.grey.shade700,
                            ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      context.flipperL10n.refresh,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool isLoading = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: isLoading ? null : onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: _metrics.actionButtonSize,
            height: _metrics.actionButtonSize,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey.shade300),
              borderRadius: BorderRadius.circular(12),
            ),
            child: isLoading
                ? Padding(
                    padding: EdgeInsets.all(_metrics.isCompact ? 8.0 : 12.0),
                    child: const CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : Icon(
                    icon,
                    size: _metrics.actionIconSize,
                    color: Colors.grey.shade600,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildReportTypeSwitch(bool showDetailed) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.grey[200],
        borderRadius: BorderRadius.circular(12),
      ),
      padding: EdgeInsets.all(_metrics.isCompact ? 3 : 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildSwitchOption(
            context.flipperL10n.txListSummarized,
            !showDetailed,
            () {
              if (showDetailed) {
                ref.read(toggleBooleanValueProvider.notifier).toggleReport();
              }
            },
          ),
          _buildSwitchOption(
            context.flipperL10n.txListDetailed,
            showDetailed,
            () {
              if (!showDetailed) {
                ref.read(toggleBooleanValueProvider.notifier).toggleReport();
                ref.invalidate(transactionItemListProvider);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchOption(String label, bool isSelected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        padding: EdgeInsets.symmetric(
          horizontal: _metrics.toggleHorizontalPadding,
          vertical: _metrics.toggleVerticalPadding,
        ),
        decoration: BoxDecoration(
          color: isSelected ? _kReportPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: isSelected ? Colors.white : Colors.grey[600],
            fontSize: _metrics.toggleFontSize,
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    AsyncValue<List<dynamic>> dataProvider,
    List<ITransaction>? transactions,
    List<TransactionItem>? transactionItems,
    Map<String, TransactionPaymentSums>? paymentSumsByTransactionId,
    DateTime? startDate,
    DateTime? endDate,
    bool showDetailed,
    TransactionReportFilters filters, {
    required int totalRows,
    required int pageIndex,
    required int rowsPerPage,
    Map<String, TransactionReportCashierProfile>? cashierDirectory,
  }) {
    final forceRealData = !(ProxyService.box.enableDebug() ?? false);

    return dataProvider.when(
      data: (data) {
        if (data.isEmpty) {
          return Column(
            children: [
              if (widget.hideHeader)
                Align(
                  alignment: Alignment.centerLeft,
                  child: _buildReportTypeSwitch(showDetailed),
                ),
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.receipt_long,
                        size: 60,
                        color: Colors.grey[400],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        context.flipperL10n.txListNoTransactions,
                        style: TextStyle(fontSize: 18, color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        final validStartDate =
            startDate ?? DateTime.now().subtract(const Duration(days: 7));
        final validEndDate = endDate ?? DateTime.now();

        if (filters.viewMode == TransactionReportViewMode.chart) {
          final chartSnap = ref.watch(
            transactionReportChartSnapshotProvider(forceRealData),
          );
          return chartSnap.when(
            data: (reportSnap) {
              return SalesByCashierChart(
                transactions: reportSnap.transactions,
                paymentSumsByTransactionId:
                    reportSnap.paymentSumsByTransactionId,
                cashierDirectory: cashierDirectory,
              );
            },
            loading: () => _buildLoadingState(),
            error: (e, s) => _buildErrorState(e),
          );
        }

        return DataView(
          key: dataViewKey,
          transactions: transactions,
          transactionItems: transactionItems,
          paymentSumsByTransactionId: paymentSumsByTransactionId,
          startDate: validStartDate,
          endDate: validEndDate,
          rowsPerPage: rowsPerPage,
          showDetailedReport: showDetailed,
          showDetailed: showDetailed,
          showActionsRow: false,
          showKpiStrip: false,
          contentPadding: EdgeInsets.zero,
          cashierDirectory: cashierDirectory,
          workBookKey: workBookKey,
          forceEmpty: data.isEmpty,
          disablePagination: false,
          serverSidePaging: totalRows > 0,
          serverSideTotalRowCount: totalRows > 0 ? totalRows : null,
          externalPageIndex: pageIndex,
          onServerSidePageChange: ref
              .read(transactionReportPageIndexProvider.notifier)
              .setPage,
          metrics: _metrics,
        );
      },
      loading: () => _buildLoadingState(),
      error: (error, stackTrace) => _buildErrorState(error),
    );
  }

  Widget _buildLoadingState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.blue.withValues(alpha: 0.05),
              shape: BoxShape.circle,
            ),
            child: const CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(height: 24),
          Text(
            context.flipperL10n.txListPreparingReports,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey[700],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            context.flipperL10n.txListMightTakeMoment,
            style: TextStyle(fontSize: 13, color: Colors.grey[500]),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(Object error) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.error_outline_rounded,
                size: 40,
                color: Colors.red,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              context.flipperL10n.txListSomethingWentWrong,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.grey[800],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              error.toString(),
              style: TextStyle(
                fontSize: 14,
                color: Colors.grey[600],
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: () {
                // Invalidate providers to retry
                ref.invalidate(transactionItemListProvider);
                ref.invalidate(
                  transactionReportSnapshotProvider(
                    forceRealData: !(ProxyService.box.enableDebug() ?? false),
                  ),
                );
                ref.invalidate(
                  transactionListProvider(
                    forceRealData: !(ProxyService.box.enableDebug() ?? false),
                  ),
                );
              },
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.flipperL10n.dashTryAgain),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue[700],
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
