import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/daily_report_download_client.dart';
import 'package:flipper_models/models/daily_report_file.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_models/providers/daily_report_files_provider.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:flipper_dashboard/widgets/dashboard_quick_access_svgs.dart';

// Aligned with shift history / embedded dashboard screens.
// Brand tokens come from flipper_design_system; the soft tints are derived
// from the brand teal so the page matches the rest of the app (no black).
const Color _kBg = Color(0xFFFAFAFB);
const Color _kBlue = FlipperColors.primary;
const Color _kBlueInk = Color(0xFF007E99);
const Color _kBlueSoft = Color(0xFFE6F9FD);
const Color _kBlueSoftBorder = Color(0xFFB3EBF7);
const Color _kGreen = Color(0xFF1BAF7A);
const Color _kTextPrimary = FlipperColors.onSurface;
// Darker than FlipperColors.mediumGrey (3.6:1 on white): normal-size text
// needs at least 4.5:1 on white and on _kBg.
const Color _kTextMuted = Color(0xFF6B6B6B);
const Color _kBorder = FlipperColors.border;
const Color _kSelectedRow = _kBlueSoft;
const Color _kGreenSoft = Color(0xFFE8F7F1);
const Color _kSurfaceAlt = Color(0xFFF6F6F7);

enum _DateRangeFilter {
  allTime,
  last7Days,
  last30Days,
  last90Days,
  thisMonth,
  lastMonth;

  String label(FlipperAppLocalizations l10n) => switch (this) {
    allTime => l10n.dailyReportFilesRangeAllTime,
    last7Days => l10n.dailyReportFilesRangeLast7Days,
    last30Days => l10n.dailyReportFilesRangeLast30Days,
    last90Days => l10n.dailyReportFilesRangeLast90Days,
    thisMonth => l10n.dailyReportFilesRangeThisMonth,
    lastMonth => l10n.dailyReportFilesRangeLastMonth,
  };
}

enum _SortOrder {
  newestFirst,
  oldestFirst,
  nameAsc,
  nameDesc;

  String label(FlipperAppLocalizations l10n) => switch (this) {
    newestFirst => l10n.dailyReportFilesSortNewest,
    oldestFirst => l10n.dailyReportFilesSortOldest,
    nameAsc => l10n.dailyReportFilesSortNameAsc,
    nameDesc => l10n.dailyReportFilesSortNameDesc,
  };
}

enum _TypeFilter {
  all,
  transactions,
  merged;

  String label(FlipperAppLocalizations l10n) => switch (this) {
    all => l10n.dailyReportFilesTypeAll,
    transactions => l10n.dailyReportFilesTypeTransactions,
    merged => l10n.dailyReportFilesTypeMerged,
  };
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}

Future<T?> _showToolbarMenu<T extends Object>({
  required BuildContext anchorContext,
  required List<T> options,
  required String Function(T option) label,
  required T? selected,
}) async {
  final button = anchorContext.findRenderObject() as RenderBox?;
  if (button == null) return null;
  final overlay =
      Overlay.of(anchorContext).context.findRenderObject() as RenderBox?;
  if (overlay == null) return null;

  final topLeft = button.localToGlobal(Offset.zero, ancestor: overlay);
  final bottomRight = button.localToGlobal(
    button.size.bottomRight(Offset.zero),
    ancestor: overlay,
  );

  return showMenu<T>(
    context: anchorContext,
    position: RelativeRect.fromRect(
      Rect.fromPoints(topLeft, bottomRight),
      Offset.zero & overlay.size,
    ),
    color: Colors.white,
    elevation: 8,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    items: [
      for (final option in options)
        PopupMenuItem<T>(
          value: option,
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: option == selected
                    ? const Icon(Icons.check, size: 18, color: _kBlue)
                    : null,
              ),
              Expanded(
                child: Text(
                  label(option),
                  style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w600,
                    color: _kTextPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class DailyReportFilesScreen extends ConsumerStatefulWidget {
  const DailyReportFilesScreen({super.key});

  @override
  ConsumerState<DailyReportFilesScreen> createState() =>
      _DailyReportFilesScreenState();
}

class _DailyReportFilesScreenState
    extends ConsumerState<DailyReportFilesScreen> {
  // Use a row-unique key (not only `id`) because some Ditto rows can share IDs
  // (e.g. migrated docs missing `_id`/`id`, or repeated exports).
  final Set<String> _selectedKeys = {};
  bool _batchBusy = false;
  String? _batchAction;
  String? _singleBusyId;
  DailyReportFile? _previewFile;
  Future<DailyReportPreviewResponse>? _previewFuture;
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  _DateRangeFilter _dateRange = _DateRangeFilter.last7Days;
  _SortOrder _sortOrder = _SortOrder.newestFirst;
  _TypeFilter _typeFilter = _TypeFilter.all;
  bool _groupByDay = true;
  bool _refreshing = false;
  Timer? _autoSyncTimer;
  Future<void>? _refreshInFlight;

  @override
  void initState() {
    super.initState();
    _autoSyncTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      unawaited(_onRefresh());
    });
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _onRefresh() async {
    final branchId = ProxyService.box.getBranchId() ?? '';
    if (branchId.isEmpty) return;
    if (_refreshInFlight != null) {
      return _refreshInFlight;
    }

    final run = () async {
      setState(() => _refreshing = true);
      try {
        await ProxyService.getStrategy(
          Strategy.capella,
        ).refreshDailyReportFilesFromCloud(branchId: branchId);
        ref.invalidate(dailyReportFilesProvider(branchId));
        await ref.read(dailyReportFilesProvider(branchId).future);
      } finally {
        _refreshInFlight = null;
        if (mounted) setState(() => _refreshing = false);
      }
    }();

    _refreshInFlight = run;
    return run;
  }

  void _toggleAll(List<DailyReportFile> files, {required bool select}) {
    setState(() {
      _selectedKeys.clear();
      if (select) {
        _selectedKeys.addAll(files.map(_rowKey));
      }
    });
  }

  String _rowKey(DailyReportFile f) {
    final created = f.createdAt?.toUtc().toIso8601String() ?? '';
    final key = (f.s3ObjectKey ?? '').trim();
    final id = f.id.trim();
    return '$id|$created|$key';
  }

  DateTime? _fileReportDate(DailyReportFile file) {
    final day = (file.day ?? '').trim();
    if (day.isNotEmpty) {
      final parsed = DateTime.tryParse(day);
      if (parsed != null) {
        return DateTime(parsed.year, parsed.month, parsed.day);
      }
    }
    final created = file.createdAt?.toLocal();
    if (created == null) return null;
    return DateTime(created.year, created.month, created.day);
  }

  bool _matchesDateRange(DailyReportFile file) {
    if (_dateRange == _DateRangeFilter.allTime) return true;
    final date = _fileReportDate(file);
    if (date == null) return false;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    switch (_dateRange) {
      case _DateRangeFilter.allTime:
        return true;
      case _DateRangeFilter.last7Days:
        return !date.isBefore(today.subtract(const Duration(days: 6)));
      case _DateRangeFilter.last30Days:
        return !date.isBefore(today.subtract(const Duration(days: 29)));
      case _DateRangeFilter.last90Days:
        return !date.isBefore(today.subtract(const Duration(days: 89)));
      case _DateRangeFilter.thisMonth:
        return date.year == today.year && date.month == today.month;
      case _DateRangeFilter.lastMonth:
        final lastMonth = DateTime(today.year, today.month - 1, 1);
        return date.year == lastMonth.year && date.month == lastMonth.month;
    }
  }

  bool _matchesTypeFilter(DailyReportFile file) {
    final isMerged = (file.fileName ?? '').toLowerCase().contains('merged');
    switch (_typeFilter) {
      case _TypeFilter.all:
        return true;
      case _TypeFilter.merged:
        return isMerged;
      case _TypeFilter.transactions:
        return !isMerged;
    }
  }

  int _compareFiles(DailyReportFile a, DailyReportFile b) {
    switch (_sortOrder) {
      case _SortOrder.newestFirst:
        final ac = a.createdAt;
        final bc = b.createdAt;
        if (ac != null && bc != null && ac != bc) {
          return bc.compareTo(ac);
        }
        return _FileRow._displayName(b).compareTo(_FileRow._displayName(a));
      case _SortOrder.oldestFirst:
        final ac = a.createdAt;
        final bc = b.createdAt;
        if (ac != null && bc != null && ac != bc) {
          return ac.compareTo(bc);
        }
        return _FileRow._displayName(a).compareTo(_FileRow._displayName(b));
      case _SortOrder.nameAsc:
        return _FileRow._displayName(a).compareTo(_FileRow._displayName(b));
      case _SortOrder.nameDesc:
        return _FileRow._displayName(b).compareTo(_FileRow._displayName(a));
    }
  }

  List<DailyReportFile> _applyFilters(List<DailyReportFile> files) {
    var result = files
        .where(_matchesDateRange)
        .where(_matchesTypeFilter)
        .toList(growable: false);

    final q = _search.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      result = result.where((f) => f.matchesSearch(q)).toList(growable: false);
    }

    result.sort(_compareFiles);
    return result;
  }

  void _clearListFilters() {
    setState(() {
      _search.clear();
      _dateRange = _DateRangeFilter.allTime;
      _typeFilter = _TypeFilter.all;
      _sortOrder = _SortOrder.newestFirst;
    });
  }

  Future<void> _onShareOne(DailyReportFile file) async {
    if (kIsWeb) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesShareUnsupportedWeb,
        type: NotificationType.error,
      );
      return;
    }
    setState(() => _singleBusyId = _rowKey(file));
    try {
      final path = await _download(file, openAfterSave: false);
      if (path != null) {
        await Share.shareXFiles([
          XFile(path),
        ], subject: context.flipperL10n.dailyReportFilesShareSubjectOne);
      }
    } on DailyReportDownloadException catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _singleBusyId = null);
    }
  }

  Future<void> _pickDateRange(BuildContext anchorContext) async {
    final picked = await _showToolbarMenu<_DateRangeFilter>(
      anchorContext: anchorContext,
      options: _DateRangeFilter.values,
      label: (option) => option.label(context.flipperL10n),
      selected: _dateRange,
    );
    if (!mounted || picked == null || picked == _dateRange) return;
    setState(() => _dateRange = picked);
  }

  Future<void> _pickSortOrder(BuildContext anchorContext) async {
    final picked = await _showToolbarMenu<_SortOrder>(
      anchorContext: anchorContext,
      options: _SortOrder.values,
      label: (option) => option.label(context.flipperL10n),
      selected: _sortOrder,
    );
    if (!mounted || picked == null || picked == _sortOrder) return;
    setState(() => _sortOrder = picked);
  }

  Future<void> _pickTypeFilter(BuildContext anchorContext) async {
    final picked = await _showToolbarMenu<_TypeFilter>(
      anchorContext: anchorContext,
      options: _TypeFilter.values,
      label: (option) => option.label(context.flipperL10n),
      selected: _typeFilter,
    );
    if (!mounted || picked == null || picked == _typeFilter) return;
    setState(() => _typeFilter = picked);
  }

  Future<String?> _download(
    DailyReportFile file, {
    required bool openAfterSave,
  }) async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesNoActiveBranch,
        type: NotificationType.error,
      );
      return null;
    }
    final key = file.s3ObjectKey?.trim();
    if (key == null || key.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesNoStorageKey,
        type: NotificationType.error,
      );
      return null;
    }

    final ebm = await ProxyService.strategy.ebm(
      branchId: branchId,
      fetchRemote: false,
    );

    return downloadDailyReportExcel(
      branchId: branchId,
      objectKey: key,
      dataConnectorUrl: ebm?.dataConnectorUrl,
      openAfterSave: openAfterSave,
    );
  }

  Future<void> _onDownloadOne(DailyReportFile file) async {
    setState(() => _singleBusyId = _rowKey(file));
    try {
      await _download(file, openAfterSave: true);
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.dailyReportFilesSaved(
            file.fileName ?? context.flipperL10n.dailyReportFilesReportFallback,
          ),
          type: NotificationType.success,
        );
      }
    } on DailyReportDownloadException catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _singleBusyId = null);
    }
  }

  Future<DailyReportPreviewResponse> _loadPreview(DailyReportFile file) async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) {
      throw DailyReportDownloadException(
        FlipperL10n.current.dailyReportFilesNoActiveBranch,
      );
    }
    final key = file.s3ObjectKey?.trim();
    if (key == null || key.isEmpty) {
      throw DailyReportDownloadException(
        FlipperL10n.current.dailyReportFilesNoStorageKey,
      );
    }
    final ebm = await ProxyService.strategy.ebm(
      branchId: branchId,
      fetchRemote: false,
    );
    return previewDailyReportExcel(
      branchId: branchId,
      objectKey: key,
      dataConnectorUrl: ebm?.dataConnectorUrl,
    );
  }

  void _openPreview(DailyReportFile file) {
    setState(() {
      _previewFile = file;
      _previewFuture = _loadPreview(file);
    });
  }

  void _closePreview() {
    setState(() {
      _previewFile = null;
      _previewFuture = null;
    });
  }

  Future<void> _onDownloadSelected(List<DailyReportFile> all) async {
    final selected = all
        .where((f) => _selectedKeys.contains(_rowKey(f)))
        .toList(growable: false);
    if (selected.isEmpty) return;

    setState(() {
      _batchBusy = true;
      _batchAction = 'download';
    });
    try {
      for (var i = 0; i < selected.length; i++) {
        final last = i == selected.length - 1;
        await _download(selected[i], openAfterSave: last);
      }
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.dailyReportFilesDownloaded(selected.length),
          type: NotificationType.success,
        );
      }
    } on DailyReportDownloadException catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchBusy = false;
          _batchAction = null;
          _selectedKeys.clear();
        });
      }
    }
  }

  Future<void> _onShareSelected(List<DailyReportFile> all) async {
    if (kIsWeb) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesShareUnsupportedWeb,
        type: NotificationType.error,
      );
      return;
    }

    final selected = all
        .where((f) => _selectedKeys.contains(_rowKey(f)))
        .toList(growable: false);
    if (selected.isEmpty) return;

    setState(() {
      _batchBusy = true;
      _batchAction = 'share';
    });
    try {
      final xFiles = <XFile>[];
      for (final file in selected) {
        final path = await _download(file, openAfterSave: false);
        if (path != null) {
          xFiles.add(XFile(path));
        }
      }
      if (xFiles.isEmpty) return;

      await Share.shareXFiles(
        xFiles,
        subject: context.flipperL10n.dailyReports,
      );
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.dailyReportFilesShared(xFiles.length),
          type: NotificationType.success,
        );
      }
    } on DailyReportDownloadException catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchBusy = false;
          _batchAction = null;
        });
      }
    }
  }

  Future<void> _onArchiveSelected(List<DailyReportFile> all) async {
    final selected = all
        .where((f) => _selectedKeys.contains(_rowKey(f)))
        .toList(growable: false);
    await _archiveFiles(selected, clearSelectionOnSuccess: true);
  }

  Future<void> _archiveFiles(
    List<DailyReportFile> files, {
    bool clearSelectionOnSuccess = false,
  }) async {
    if (files.isEmpty) return;

    final pending = files.where((f) => !f.isArchived).toList(growable: false);
    if (pending.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesAlreadyArchived,
        type: NotificationType.error,
      );
      return;
    }

    final archivable = pending
        .where((f) => (f.s3ObjectKey ?? '').trim().isNotEmpty)
        .toList(growable: false);
    final skipped = pending.length - archivable.length;
    if (archivable.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesSelectedNoStorageKey,
        type: NotificationType.error,
      );
      return;
    }

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesNoActiveBranch,
        type: NotificationType.error,
      );
      return;
    }

    setState(() {
      _batchBusy = true;
      _batchAction = 'archive';
    });
    try {
      final count = await ProxyService.getStrategy(
        Strategy.capella,
      ).archiveDailyReportFiles(branchId: branchId, files: pending);
      if (!mounted) return;
      if (count == 0) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.dailyReportFilesNoneArchived,
          type: NotificationType.error,
        );
      } else {
        final base = context.flipperL10n.dailyReportFilesArchived(count);
        final detail = skipped > 0
            ? context.flipperL10n.dailyReportFilesArchivedSkipped(
                base,
                '$skipped',
              )
            : base;
        showCustomSnackBarUtil(context, detail, type: NotificationType.success);
        if (clearSelectionOnSuccess) {
          setState(() => _selectedKeys.clear());
        }
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchBusy = false;
          _batchAction = null;
        });
      }
    }
  }

  Future<void> _onMergeSelected(List<DailyReportFile> all) async {
    final selected = all
        .where((f) => _selectedKeys.contains(_rowKey(f)))
        .toList(growable: false);
    if (selected.length < 2) return;

    final objectKeys = selected
        .map((f) => f.s3ObjectKey?.trim() ?? '')
        .where((key) => key.isNotEmpty)
        .toList(growable: false);
    if (objectKeys.length != selected.length) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesMergeNeedsKeys,
        type: NotificationType.error,
      );
      return;
    }

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.dailyReportFilesNoActiveBranch,
        type: NotificationType.error,
      );
      return;
    }

    setState(() {
      _batchBusy = true;
      _batchAction = 'merge';
    });
    try {
      final ebm = await ProxyService.strategy.ebm(
        branchId: branchId,
        fetchRemote: false,
      );
      await createMergedDailyReportExcel(
        branchId: branchId,
        objectKeys: objectKeys,
        dataConnectorUrl: ebm?.dataConnectorUrl,
      );
      ref.invalidate(dailyReportFilesProvider(branchId));
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.dailyReportFilesMerged(selected.length),
          type: NotificationType.success,
        );
      }
    } on DailyReportDownloadException catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e) {
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.toString(),
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchBusy = false;
          _batchAction = null;
          _selectedKeys.clear();
        });
      }
    }
  }

  String _branchName(String branchId) {
    final activeBranch = ref.watch(activeBranchProvider);
    return activeBranch.maybeWhen(
      data: (branch) {
        final name = (branch.name ?? '').trim();
        return name.isEmpty
            ? context.flipperL10n.dailyReportFilesCurrentBranch
            : name;
      },
      orElse: () => branchId.isEmpty
          ? context.flipperL10n.dailyReportFilesNoBranch
          : context.flipperL10n.dailyReportFilesCurrentBranch,
    );
  }

  @override
  Widget build(BuildContext context) {
    final branchId = ProxyService.box.getBranchId() ?? '';
    final l10n = context.flipperL10n;
    final branchName = _branchName(branchId);
    final filesAsync = ref.watch(dailyReportFilesProvider(branchId));

    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _FocusSearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _FocusSearchIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
            onInvoke: (_) {
              _searchFocus.requestFocus();
              return null;
            },
          ),
        },
        child: Scaffold(
          backgroundColor: _kBg,
          body: SafeArea(
            child: branchId.isEmpty
                ? _Shell(
                    branchName: branchName,
                    files: const <DailyReportFile>[],
                    visibleFiles: const <DailyReportFile>[],
                    selectedKeys: _selectedKeys,
                    batchBusy: _batchBusy,
                    batchAction: _batchAction,
                    search: _search,
                    searchFocus: _searchFocus,
                    dateRangeLabel: _dateRange.label(l10n),
                    sortLabel: _sortOrder.label(l10n),
                    typeLabel: _typeFilter.label(l10n),
                    groupByDay: _groupByDay,
                    onSearchChanged: (_) => setState(() {}),
                    onDateRangeTap: _pickDateRange,
                    onSortTap: _pickSortOrder,
                    onTypeTap: _pickTypeFilter,
                    onGroupByDayTap: () =>
                        setState(() => _groupByDay = !_groupByDay),
                    onSelectAll: () {},
                    onClearSelection: () {},
                    onRefresh: _onRefresh,
                    refreshing: _refreshing,
                    onDownloadSelected: null,
                    onMergeSelected: null,
                    onArchiveSelected: null,
                    onShareSelected: null,
                    child: _EmptyState(
                      title: l10n.noBranchSelected,
                      message: l10n.dailyReportFilesNoBranchSelectedBody,
                      primaryLabel: l10n.refresh,
                      onPrimary: _onRefresh,
                    ),
                  )
                : filesAsync.when(
                    loading: () => _Shell(
                      branchName: branchName,
                      files: const <DailyReportFile>[],
                      visibleFiles: const <DailyReportFile>[],
                      selectedKeys: _selectedKeys,
                      batchBusy: _batchBusy,
                      batchAction: _batchAction,
                      search: _search,
                      searchFocus: _searchFocus,
                      dateRangeLabel: _dateRange.label(l10n),
                      sortLabel: _sortOrder.label(l10n),
                      typeLabel: _typeFilter.label(l10n),
                      groupByDay: _groupByDay,
                      onSearchChanged: (_) => setState(() {}),
                      onDateRangeTap: _pickDateRange,
                      onSortTap: _pickSortOrder,
                      onTypeTap: _pickTypeFilter,
                      onGroupByDayTap: () =>
                          setState(() => _groupByDay = !_groupByDay),
                      onSelectAll: () {},
                      onClearSelection: () {},
                      onRefresh: _onRefresh,
                      refreshing: _refreshing,
                      onDownloadSelected: null,
                      onMergeSelected: null,
                      onArchiveSelected: null,
                      onShareSelected: null,
                      child: const Center(child: CircularProgressIndicator()),
                    ),
                    error: (_, __) => _Shell(
                      branchName: branchName,
                      files: const <DailyReportFile>[],
                      visibleFiles: const <DailyReportFile>[],
                      selectedKeys: _selectedKeys,
                      batchBusy: _batchBusy,
                      batchAction: _batchAction,
                      search: _search,
                      searchFocus: _searchFocus,
                      dateRangeLabel: _dateRange.label(l10n),
                      sortLabel: _sortOrder.label(l10n),
                      typeLabel: _typeFilter.label(l10n),
                      groupByDay: _groupByDay,
                      onSearchChanged: (_) => setState(() {}),
                      onDateRangeTap: _pickDateRange,
                      onSortTap: _pickSortOrder,
                      onTypeTap: _pickTypeFilter,
                      onGroupByDayTap: () =>
                          setState(() => _groupByDay = !_groupByDay),
                      onSelectAll: () {},
                      onClearSelection: () {},
                      onRefresh: _onRefresh,
                      refreshing: _refreshing,
                      onDownloadSelected: null,
                      onMergeSelected: null,
                      onArchiveSelected: null,
                      onShareSelected: null,
                      child: _EmptyState(
                        title: l10n.dailyReportFilesLoadFailed,
                        message: l10n.dailyReportFilesCheckConnection,
                        primaryLabel: l10n.retry,
                        onPrimary: _onRefresh,
                      ),
                    ),
                    data: (files) {
                      final visible = _applyFilters(files);
                      final hasActiveFilters =
                          _search.text.trim().isNotEmpty ||
                          _dateRange != _DateRangeFilter.allTime ||
                          _typeFilter != _TypeFilter.all;
                      return _Shell(
                        branchName: branchName,
                        files: files,
                        visibleFiles: visible,
                        selectedKeys: _selectedKeys,
                        batchBusy: _batchBusy,
                        batchAction: _batchAction,
                        search: _search,
                        searchFocus: _searchFocus,
                        dateRangeLabel: _dateRange.label(l10n),
                        sortLabel: _sortOrder.label(l10n),
                        typeLabel: _typeFilter.label(l10n),
                        groupByDay: _groupByDay,
                        onSearchChanged: (_) => setState(() {}),
                        onDateRangeTap: _pickDateRange,
                        onSortTap: _pickSortOrder,
                        onTypeTap: _pickTypeFilter,
                        onGroupByDayTap: () =>
                            setState(() => _groupByDay = !_groupByDay),
                        onSelectAll: () => _toggleAll(visible, select: true),
                        onClearSelection: () =>
                            _toggleAll(visible, select: false),
                        onRefresh: _onRefresh,
                        refreshing: _refreshing,
                        onDownloadSelected: _selectedKeys.isEmpty
                            ? null
                            : () => _onDownloadSelected(files),
                        onMergeSelected: _selectedKeys.length < 2
                            ? null
                            : () => _onMergeSelected(files),
                        onArchiveSelected: _selectedKeys.isEmpty
                            ? null
                            : () => _onArchiveSelected(files),
                        onShareSelected: _selectedKeys.isEmpty
                            ? null
                            : () => _onShareSelected(files),
                        previewFile: _previewFile,
                        previewFuture: _previewFuture,
                        onClosePreview: _closePreview,
                        onDownloadPreview: _previewFile == null
                            ? null
                            : () => _onDownloadOne(_previewFile!),
                        onSharePreview: _previewFile == null
                            ? null
                            : () => _onShareOne(_previewFile!),
                        child: RefreshIndicator(
                          onRefresh: _onRefresh,
                          child: visible.isEmpty
                              ? ListView(
                                  padding: EdgeInsets.zero,
                                  children: [
                                    SizedBox(
                                      height:
                                          MediaQuery.sizeOf(context).height *
                                          .36,
                                      child: _EmptyState(
                                        title: files.isEmpty
                                            ? l10n.dailyReportFilesEmptyTitle
                                            : l10n.dailyReportFilesNoMatches,
                                        message: files.isEmpty
                                            ? l10n.dailyReportFilesEmptyBody
                                            : hasActiveFilters
                                            ? l10n.dailyReportFilesNoMatchesFiltered
                                            : l10n.dailyReportFilesNoMatchesSearch,
                                        primaryLabel: files.isEmpty
                                            ? l10n.refresh
                                            : l10n.dailyReportFilesClearFilters,
                                        onPrimary: files.isEmpty
                                            ? _onRefresh
                                            : _clearListFilters,
                                      ),
                                    ),
                                  ],
                                )
                              : _GroupedFileList(
                                  files: visible,
                                  groupByDay: _groupByDay,
                                  selectedKeys: _selectedKeys,
                                  busyAll: _batchBusy,
                                  busyId: _singleBusyId,
                                  rowKeyOf: _rowKey,
                                  onToggle: (id) {
                                    setState(() {
                                      if (_selectedKeys.contains(id)) {
                                        _selectedKeys.remove(id);
                                      } else {
                                        _selectedKeys.add(id);
                                      }
                                    });
                                  },
                                  onDownload: (f) => _onDownloadOne(f),
                                  onPreview: _openPreview,
                                  onArchive: (f) => _archiveFiles([f]),
                                  onShare: _onShareOne,
                                  onSelectAll: () =>
                                      _toggleAll(visible, select: true),
                                  onClearSelection: () =>
                                      _toggleAll(visible, select: false),
                                ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({
    required this.branchName,
    required this.files,
    required this.visibleFiles,
    required this.selectedKeys,
    required this.batchBusy,
    required this.batchAction,
    required this.search,
    required this.searchFocus,
    required this.dateRangeLabel,
    required this.sortLabel,
    required this.typeLabel,
    required this.groupByDay,
    required this.onSearchChanged,
    required this.onDateRangeTap,
    required this.onSortTap,
    required this.onTypeTap,
    required this.onGroupByDayTap,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRefresh,
    this.refreshing = false,
    required this.onDownloadSelected,
    required this.onMergeSelected,
    required this.onArchiveSelected,
    required this.onShareSelected,
    required this.child,
    this.previewFile,
    this.previewFuture,
    this.onClosePreview,
    this.onDownloadPreview,
    this.onSharePreview,
  });

  final String branchName;
  final List<DailyReportFile> files;
  final List<DailyReportFile> visibleFiles;
  final Set<String> selectedKeys;
  final bool batchBusy;
  final String? batchAction;
  final TextEditingController search;
  final FocusNode searchFocus;
  final String dateRangeLabel;
  final String sortLabel;
  final String typeLabel;
  final bool groupByDay;
  final ValueChanged<String> onSearchChanged;
  final void Function(BuildContext context) onDateRangeTap;
  final void Function(BuildContext context) onSortTap;
  final void Function(BuildContext context) onTypeTap;
  final VoidCallback onGroupByDayTap;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final Future<void> Function() onRefresh;
  final bool refreshing;
  final VoidCallback? onDownloadSelected;
  final VoidCallback? onMergeSelected;
  final VoidCallback? onArchiveSelected;
  final VoidCallback? onShareSelected;
  final DailyReportFile? previewFile;
  final Future<DailyReportPreviewResponse>? previewFuture;
  final VoidCallback? onClosePreview;
  final VoidCallback? onDownloadPreview;
  final VoidCallback? onSharePreview;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final horizontalPadding = MediaQuery.sizeOf(context).width < 720
        ? 18.0
        : 36.0;

    return Stack(
      children: [
        Column(
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  0,
                  horizontalPadding,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _HeroHeader(
                      branchName: branchName,
                      dateRangeLabel: dateRangeLabel,
                      onDateRangeTap: onDateRangeTap,
                    ),
                    const SizedBox(height: 20),
                    _KpiStrip(files: visibleFiles),
                    const SizedBox(height: 12),
                    _WeekStrip(files: files),
                    const SizedBox(height: 16),
                    _ListFrame(
                      files: visibleFiles,
                      allFiles: files,
                      selectedCount: selectedKeys.length,
                      search: search,
                      sortLabel: sortLabel,
                      typeLabel: typeLabel,
                      groupByDay: groupByDay,
                      onSearchChanged: onSearchChanged,
                      onSortTap: onSortTap,
                      onTypeTap: onTypeTap,
                      onGroupByDayTap: onGroupByDayTap,
                      onSelectAll: onSelectAll,
                      onClearSelection: onClearSelection,
                      onRefresh: onRefresh,
                      refreshing: refreshing,
                      searchFocus: searchFocus,
                      child: Expanded(child: child),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (selectedKeys.isNotEmpty)
          _SelectionBar(
            selectedCount: selectedKeys.length,
            busy: batchBusy,
            busyAction: batchAction,
            onArchive: onArchiveSelected,
            onShare: onShareSelected,
            onDownload: onDownloadSelected,
            onMerge: onMergeSelected,
            onClose: onClearSelection,
          ),
        if (previewFile != null && previewFuture != null)
          _PreviewOverlay(
            file: previewFile!,
            previewFuture: previewFuture!,
            onClose: onClosePreview ?? () {},
            onDownload: onDownloadPreview,
            onShare: onSharePreview,
          ),
      ],
    );
  }
}

class _HeroHeader extends StatelessWidget {
  const _HeroHeader({
    required this.branchName,
    required this.dateRangeLabel,
    required this.onDateRangeTap,
  });

  final String branchName;
  final String dateRangeLabel;
  final void Function(BuildContext context) onDateRangeTap;

  static const _branchMarker = '\u0000';

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 860;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.flipperL10n.dailyReports,
          style: GoogleFonts.outfit(
            color: _kTextPrimary,
            fontSize: 28,
            height: 1.1,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Text.rich(
            TextSpan(
              children: [
                // Bold the branch name wherever the locale places it.
                for (final (i, part)
                    in context.flipperL10n
                        .dailyReportFilesSubtitle(_branchMarker)
                        .split(_branchMarker)
                        .indexed) ...[
                  if (i > 0)
                    TextSpan(
                      text: branchName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: _kTextPrimary,
                      ),
                    ),
                  if (part.isNotEmpty) TextSpan(text: part),
                ],
              ],
            ),
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Flex(
        direction: compact ? Axis.vertical : Axis.horizontal,
        crossAxisAlignment: compact
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.end,
        children: [
          if (compact) titleBlock else Expanded(child: titleBlock),
          SizedBox(width: compact ? 0 : 16, height: compact ? 16 : 0),
          _HeaderButton(
            icon: DashboardQuickAccessSvgs.calendar,
            label: dateRangeLabel,
            trailing: DashboardQuickAccessSvgs.chevronDown,
            onTap: onDateRangeTap,
          ),
        ],
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
  });

  final String icon;
  final String label;
  final void Function(BuildContext context) onTap;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onTap(context),
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _kBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DashboardQuickAccessSvgs.assetIcon(
                icon,
                size: 18,
                color: _kTextMuted,
              ),
              const SizedBox(width: 9),
              Text(
                label,
                style: GoogleFonts.outfit(
                  color: _kTextPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                DashboardQuickAccessSvgs.assetIcon(
                  trailing!,
                  size: 18,
                  color: _kTextMuted,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _KpiStrip extends StatelessWidget {
  const _KpiStrip({required this.files});

  final List<DailyReportFile> files;

  static final _time = DateFormat.jm();

  @override
  Widget build(BuildContext context) {
    final days = files
        .map((f) => (f.day ?? '').trim())
        .where((day) => day.isNotEmpty)
        .toSet()
        .length;
    final latest = files
        .where((f) => f.createdAt != null)
        .map((f) => f.createdAt!)
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final ready = files
        .where((f) => (f.s3ObjectKey ?? '').trim().isNotEmpty)
        .length;
    final l10n = context.flipperL10n;

    final cells = <Widget>[
      _KpiCell(
        label: l10n.dailyReportFilesKpiFiles,
        value: NumberFormat.decimalPattern().format(files.length),
        caption: files.isEmpty
            ? l10n.dailyReportFilesKpiNoneYet
            : l10n.dailyReportFilesKpiAvailable,
      ),
      _KpiCell(
        label: l10n.dailyReportFilesKpiReportDays,
        value: NumberFormat.decimalPattern().format(days),
        caption: l10n.dailyReportFilesKpiDaysGrouped(days),
      ),
      _KpiCell(
        label: l10n.dailyReportFilesKpiReadyFiles,
        value: NumberFormat.decimalPattern().format(ready),
        caption: l10n.dailyReportFilesKpiWithStorageKeys,
      ),
      _KpiCell(
        label: l10n.dailyReportFilesKpiLastGenerated,
        value: latest == null ? '--' : _time.format(latest.toLocal()),
        caption: latest == null
            ? l10n.dailyReportFilesKpiNoExports
            : _relativeDay(l10n, latest),
      ),
    ];

    return Row(
      children: [
        for (final (i, cell) in cells.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(child: cell),
        ],
      ],
    );
  }

  static String _relativeDay(FlipperAppLocalizations l10n, DateTime date) {
    final local = date.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return l10n.dailyReportFilesToday;
    if (diff == 1) return l10n.dailyReportFilesYesterday;
    return DateFormat.MMMd().format(local);
  }
}

class _KpiCell extends StatelessWidget {
  const _KpiCell({
    required this.label,
    required this.value,
    required this.caption,
  });

  final String label;
  final String value;
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              color: _kTextPrimary,
              fontSize: 24,
              height: 1.15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

/// Last 7 days at a glance: a tick when a report exists for that day.
class _WeekStrip extends StatelessWidget {
  const _WeekStrip({required this.files});

  final List<DailyReportFile> files;

  static String _key(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < 720) return const SizedBox.shrink();
    final have = <String>{};
    for (final f in files) {
      final day = (f.day ?? '').trim();
      if (day.isNotEmpty) {
        final parsed = DateTime.tryParse(day);
        if (parsed != null) have.add(_key(parsed));
        continue;
      }
      final created = f.createdAt?.toLocal();
      if (created != null) have.add(_key(created));
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = [
      for (var i = 6; i >= 0; i--)
        DateTime(today.year, today.month, today.day - i),
    ];
    return Row(
      children: [
        for (final (i, d) in days.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: _WeekDay(
              date: d,
              hasReport: have.contains(_key(d)),
              isToday: d == today,
            ),
          ),
        ],
      ],
    );
  }
}

class _WeekDay extends StatelessWidget {
  const _WeekDay({
    required this.date,
    required this.hasReport,
    required this.isToday,
  });

  final DateTime date;
  final bool hasReport;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    // One label for the whole cell: the date and whether it has a report.
    return Semantics(
      container: true,
      excludeSemantics: true,
      label:
          '${DateFormat.yMMMMEEEEd().format(date)}, '
          '${hasReport ? l10n.dailyReportFilesDayHasReport : l10n.dailyReportFilesDayNoReport}',
      child: _cell(),
    );
  }

  Widget _cell() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: hasReport ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isToday ? _kBlue : _kBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  DateFormat.E().format(date).toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.outfit(
                    color: _kTextMuted,
                    fontSize: 11,
                    letterSpacing: .6,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${date.day}',
                  style: GoogleFonts.outfit(
                    color: hasReport ? _kTextPrimary : _kTextMuted,
                    fontSize: 18,
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hasReport ? _kGreenSoft : _kSurfaceAlt,
              shape: BoxShape.circle,
            ),
            child: Icon(
              hasReport ? Icons.check_rounded : Icons.remove_rounded,
              size: 14,
              color: hasReport ? _kGreen : const Color(0xFFB5B5B8),
            ),
          ),
        ],
      ),
    );
  }
}

class _ListFrame extends StatelessWidget {
  const _ListFrame({
    required this.files,
    required this.allFiles,
    required this.selectedCount,
    required this.search,
    required this.searchFocus,
    required this.sortLabel,
    required this.typeLabel,
    required this.groupByDay,
    required this.onSearchChanged,
    required this.onSortTap,
    required this.onTypeTap,
    required this.onGroupByDayTap,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRefresh,
    this.refreshing = false,
    required this.child,
  });

  final List<DailyReportFile> files;
  final List<DailyReportFile> allFiles;
  final int selectedCount;
  final TextEditingController search;
  final FocusNode searchFocus;
  final String sortLabel;
  final String typeLabel;
  final bool groupByDay;
  final ValueChanged<String> onSearchChanged;
  final void Function(BuildContext context) onSortTap;
  final void Function(BuildContext context) onTypeTap;
  final VoidCallback onGroupByDayTap;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final Future<void> Function() onRefresh;
  final bool refreshing;
  final Widget child;

  bool? get _headerCheckboxValue {
    if (selectedCount == 0) return false;
    if (selectedCount == allFiles.length) return true;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _kBorder),
        ),
        child: Column(
          children: [
            Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: _kBorder)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 26,
                    height: 26,
                    child: Checkbox(
                      tristate: true,
                      value: _headerCheckboxValue,
                      onChanged: (_) {
                        if (selectedCount > 0) {
                          onClearSelection();
                        } else {
                          onSelectAll();
                        }
                      },
                      activeColor: _kBlue,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Text(
                    selectedCount > 0
                        ? context.flipperL10n.dailyReportFilesSelectedCount(
                            '$selectedCount',
                          )
                        : context.flipperL10n.dailyReportFilesFileCount(
                            allFiles.length,
                          ),
                    style: GoogleFonts.outfit(
                      color: _kTextPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (selectedCount > 0)
                    TextButton(
                      onPressed: onClearSelection,
                      style: TextButton.styleFrom(
                        foregroundColor: _kTextMuted,
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        context.flipperL10n.clearSelection,
                        style: GoogleFonts.outfit(
                          decoration: TextDecoration.underline,
                          decorationColor: _kTextMuted,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  const SizedBox(width: 18),
                  DashboardQuickAccessSvgs.assetIcon(
                    DashboardQuickAccessSvgs.clock,
                    size: 15,
                    color: _kTextMuted,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    context.flipperL10n.dailyReportFilesAutoSync,
                    style: GoogleFonts.outfit(
                      color: _kTextMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              height: 62,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(bottom: BorderSide(color: _kBorder)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: search,
                      focusNode: searchFocus,
                      onChanged: onSearchChanged,
                      style: GoogleFonts.outfit(
                        color: _kTextPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                      decoration: InputDecoration(
                        hintText:
                            context.flipperL10n.dailyReportFilesSearchHint,
                        hintStyle: GoogleFonts.outfit(
                          color: _kTextMuted,
                          fontSize: 15,
                          fontWeight: FontWeight.w400,
                        ),
                        prefixIcon: Padding(
                          padding: const EdgeInsets.all(13),
                          child: DashboardQuickAccessSvgs.assetIcon(
                            DashboardQuickAccessSvgs.search,
                            size: 20,
                            color: _kTextMuted,
                          ),
                        ),
                        // ⌘K is a keyboard shortcut hint; phones have no
                        // keyboard to press it on.
                        suffixIcon:
                            MediaQuery.sizeOf(context).width <
                                PosLayoutBreakpoints.mobileLayoutMaxWidth
                            ? null
                            : Tooltip(
                                message: context
                                    .flipperL10n
                                    .dailyReportFilesFocusSearch,
                                child: GestureDetector(
                                  onTap: () => searchFocus.requestFocus(),
                                  child: Container(
                                    width: 42,
                                    alignment: Alignment.center,
                                    margin: const EdgeInsets.all(7),
                                    decoration: BoxDecoration(
                                      color: _kSurfaceAlt,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: _kBorder),
                                    ),
                                    child: Text(
                                      '⌘K',
                                      style: GoogleFonts.outfit(
                                        color: _kTextMuted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                        filled: true,
                        fillColor: _kBg,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: _outline(),
                        enabledBorder: _outline(),
                        focusedBorder: _outline(color: _kBlue),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      reverse: true,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ToolChip(
                            icon: DashboardQuickAccessSvgs.filter,
                            label:
                                context.flipperL10n.dailyReportFilesTypeLabel,
                            value: typeLabel,
                            onTap: onTypeTap,
                          ),
                          const SizedBox(width: 8),
                          _ToolChip(
                            icon: DashboardQuickAccessSvgs.sortDesc,
                            label:
                                context.flipperL10n.dailyReportFilesSortLabel,
                            value: sortLabel,
                            onTap: onSortTap,
                          ),
                          const SizedBox(width: 8),
                          _ToolChip(
                            icon: DashboardQuickAccessSvgs.group,
                            label: '',
                            value: groupByDay
                                ? context.flipperL10n.dailyReportFilesGroupByDay
                                : context.flipperL10n.dailyReportFilesFlatList,
                            filled: groupByDay,
                            onTap: (_) => onGroupByDayTap(),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: context.flipperL10n.refresh,
                            onPressed: refreshing ? null : onRefresh,
                            icon: refreshing
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : DashboardQuickAccessSvgs.assetIcon(
                                    DashboardQuickAccessSvgs.refresh,
                                    color: _kTextMuted,
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }

  OutlineInputBorder _outline({Color color = _kBorder}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: color),
    );
  }
}

class _ToolChip extends StatelessWidget {
  const _ToolChip({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    this.filled = false,
  });

  final String icon;
  final String label;
  final String value;
  final void Function(BuildContext context) onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: filled ? _kBlueSoft : Colors.white,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: () => onTap(context),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: filled ? _kBlueSoftBorder : _kBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DashboardQuickAccessSvgs.assetIcon(
                icon,
                size: 17,
                color: filled ? _kBlueInk : _kTextMuted,
              ),
              if (label.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  label,
                  style: GoogleFonts.outfit(
                    color: _kTextMuted,
                    fontSize: 14,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Text(
                value,
                style: GoogleFonts.outfit(
                  color: filled ? _kBlueInk : _kTextPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (!filled) ...[
                const SizedBox(width: 4),
                DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.chevronDown,
                  size: 17,
                  color: _kTextMuted,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupedFileList extends StatelessWidget {
  const _GroupedFileList({
    required this.files,
    required this.groupByDay,
    required this.selectedKeys,
    required this.busyAll,
    required this.busyId,
    required this.rowKeyOf,
    required this.onToggle,
    required this.onDownload,
    required this.onPreview,
    required this.onArchive,
    required this.onShare,
    required this.onSelectAll,
    required this.onClearSelection,
  });

  final List<DailyReportFile> files;
  final bool groupByDay;
  final Set<String> selectedKeys;
  final bool busyAll;
  final String? busyId;
  final String Function(DailyReportFile) rowKeyOf;
  final void Function(String id) onToggle;
  final void Function(DailyReportFile file) onDownload;
  final void Function(DailyReportFile file) onPreview;
  final void Function(DailyReportFile file) onArchive;
  final void Function(DailyReportFile file) onShare;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;

  Widget _buildRow(DailyReportFile f) {
    final rowKey = rowKeyOf(f);
    final isSelected = selectedKeys.contains(rowKey);
    final busy = busyAll ? isSelected : (busyId == rowKey);
    return _FileRow(
      file: f,
      selected: isSelected,
      busy: busy,
      onToggle: () => onToggle(rowKey),
      onDownload: () => onDownload(f),
      onPreview: () => onPreview(f),
      onArchive: () => onArchive(f),
      onShare: () => onShare(f),
    );
  }

  // Group key for files with neither a report day nor a created date.
  static const _unknownDateKey = '~unknown';

  static final _dfHeader = DateFormat('MMM dd, yyyy');

  String _groupKey(DailyReportFile f) {
    final day = (f.day ?? '').trim();
    if (day.isNotEmpty) return day;
    final created = f.createdAt;
    if (created != null) {
      final d = created.toLocal();
      return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    }
    return _unknownDateKey;
  }

  String _prettyGroupLabel(FlipperAppLocalizations l10n, String key) {
    if (key == _unknownDateKey) {
      return l10n.dailyReportFilesUnknownDate.toUpperCase();
    }
    final dt = DateTime.tryParse(key);
    if (dt != null) return _dfHeader.format(dt).toUpperCase();
    return key.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    if (!groupByDay) {
      return ListView(
        padding: const EdgeInsets.only(bottom: 112),
        children: files.map(_buildRow).toList(growable: false),
      );
    }

    final groups = <String, List<DailyReportFile>>{};
    for (final f in files) {
      groups.putIfAbsent(_groupKey(f), () => <DailyReportFile>[]).add(f);
    }
    final orderedKeys = groups.keys.toList()..sort((a, b) => b.compareTo(a));

    final now = DateTime.now();
    final todayKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    return ListView(
      padding: const EdgeInsets.only(bottom: 112),
      children: [
        for (final key in orderedKeys) ...[
          _GroupHeader(
            title: _prettyGroupLabel(context.flipperL10n, key),
            count: groups[key]!.length,
            isToday: key == todayKey,
          ),
          ...groups[key]!.map(_buildRow),
        ],
      ],
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.title,
    required this.count,
    this.isToday = false,
  });

  final String title;
  final int count;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: const BoxDecoration(
        color: _kBg,
        border: Border(bottom: BorderSide(color: _kBorder)),
      ),
      child: Row(
        children: [
          Text(
            title,
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.0,
            ),
          ),
          if (isToday) ...[
            const SizedBox(width: 12),
            Container(
              height: 22,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _kBorder),
              ),
              child: Text(
                context.flipperL10n.dailyReportFilesToday,
                style: GoogleFonts.outfit(
                  color: _kTextMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
          const Spacer(),
          Text(
            context.flipperL10n.dailyReportFilesFileCount(count),
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.file,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onDownload,
    required this.onPreview,
    required this.onArchive,
    required this.onShare,
  });

  final DailyReportFile file;
  final bool selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onDownload;
  final VoidCallback onPreview;
  final VoidCallback onArchive;
  final VoidCallback onShare;

  static final _time = DateFormat.jm();

  @override
  Widget build(BuildContext context) {
    final name = _displayName(file);
    final created = file.createdAt;
    final category = _categoryLabel(file);

    return Material(
      color: selected ? _kSelectedRow : Colors.white,
      child: InkWell(
        onTap: busy ? null : onPreview,
        hoverColor: _kBlueSoft.withValues(alpha: .5),
        child: Container(
          height: 72,
          decoration: BoxDecoration(
            border: selected
                ? const Border(
                    left: BorderSide(color: _kBlue, width: 3),
                    bottom: BorderSide(color: _kBorder),
                  )
                : const Border(bottom: BorderSide(color: _kBorder)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              Checkbox(
                value: selected,
                onChanged: busy ? null : (_) => onToggle(),
                activeColor: _kBlue,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 40,
                height: 40,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _kBorder),
                ),
                child: DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.fileExcel,
                  size: 28,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.outfit(
                              color: _kTextPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '.xlsx',
                          style: GoogleFonts.outfit(
                            color: _kTextMuted,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_isNew(file)) const _NewPill(compact: true),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text(
                          created == null
                              ? '--'
                              : _time.format(created.toLocal()),
                          style: _metaStyle(context, strong: true),
                        ),
                        const SizedBox(width: 10),
                        _Dot(),
                        const SizedBox(width: 10),
                        Text(
                          file.day ??
                              context.flipperL10n.dailyReportFilesNoReportDay,
                          style: _metaStyle(context),
                        ),
                        if (category != null) ...[
                          const SizedBox(width: 10),
                          _Dot(),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              category,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _metaStyle(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 18),
              _StatusPill(ready: (file.s3ObjectKey ?? '').trim().isNotEmpty),
              const SizedBox(width: 18),
              IconButton(
                tooltip: context.flipperL10n.dailyReportFilesPreview,
                onPressed: busy ? null : onPreview,
                icon: DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.eye,
                  size: 20,
                  color: _kTextMuted,
                ),
              ),
              IconButton(
                tooltip: context.flipperL10n.dailyReportFilesDownload,
                onPressed: busy ? null : onDownload,
                icon: busy
                    ? const SizedBox(
                        width: 19,
                        height: 19,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : DashboardQuickAccessSvgs.assetIcon(
                        DashboardQuickAccessSvgs.download,
                        size: 21,
                        color: _kBlueInk,
                      ),
              ),
              PopupMenuButton<String>(
                tooltip: context.flipperL10n.dailyReportFilesMoreActions,
                enabled: !busy,
                onSelected: (action) {
                  switch (action) {
                    case 'download':
                      onDownload();
                    case 'share':
                      onShare();
                    case 'archive':
                      onArchive();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'download',
                    child: Text(context.flipperL10n.dailyReportFilesDownload),
                  ),
                  PopupMenuItem(
                    value: 'share',
                    child: Text(context.flipperL10n.dailyReportFilesShare),
                  ),
                  PopupMenuItem(
                    value: 'archive',
                    child: Text(context.flipperL10n.dailyReportFilesArchive),
                  ),
                ],
                icon: DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.more,
                  size: 22,
                  color: _kTextMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _displayName(DailyReportFile file) {
    final raw = (file.fileName ?? file.type).trim();
    if (raw.isEmpty)
      return FlipperL10n.current.dailyReportFilesNameDailyTransactions;
    final lower = raw.toLowerCase();
    if (lower.contains('merged')) {
      return _mergedDisplayName(raw);
    }
    final reportName = file.reportName;
    if (reportName != null) return reportName;
    if (lower.contains('daily_transactions') ||
        lower.contains('daily transactions') ||
        file.type.toLowerCase().contains('transaction')) {
      return FlipperL10n.current.dailyReportFilesNameDailyTransactions;
    }
    if (lower.contains('sales_summary') || lower.contains('sales summary')) {
      return FlipperL10n.current.dailyReportFilesNameSalesSummary;
    }
    if (lower.contains('payments_breakdown') ||
        lower.contains('payments breakdown')) {
      return FlipperL10n.current.dailyReportFilesNamePaymentsBreakdown;
    }
    if (lower.contains('stock_movement') || lower.contains('stock movement')) {
      return FlipperL10n.current.dailyReportFilesNameStockMovement;
    }
    final withoutExtension = raw.replaceAll(
      RegExp(r'\.xlsx$', caseSensitive: false),
      '',
    );
    final withoutDate = withoutExtension.replaceAll(
      RegExp(r'[\s_-]*\d{4}[\s_-]?\d{2}[\s_-]?\d{2}.*$'),
      '',
    );
    final withoutHash = withoutDate.replaceAll(
      RegExp(r'[\s_-]*[a-f0-9]{8,}.*$', caseSensitive: false),
      '',
    );
    final cleaned = withoutHash
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty)
      return FlipperL10n.current.dailyReportFilesNameDailyTransactions;
    return cleaned
        .split(' ')
        .map(
          (word) => word.isEmpty
              ? word
              : '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}',
        )
        .join(' ');
  }

  static String _mergedDisplayName(String raw) {
    final withoutExtension = raw.replaceAll(
      RegExp(r'\.xlsx$', caseSensitive: false),
      '',
    );
    final dates = RegExp(
      r'\d{4}-\d{2}-\d{2}',
    ).allMatches(withoutExtension).map((m) => m.group(0)!).toList();
    if (dates.length >= 2) {
      return FlipperL10n.current.dailyReportFilesMergedRange(
        dates.first,
        dates.last,
      );
    }
    if (dates.length == 1) {
      return FlipperL10n.current.dailyReportFilesMergedDay(dates.first);
    }
    return withoutExtension
        .replaceAll(
          RegExp(r'^daily[-_\s]*transactions[-_\s]*', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'[-_]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _shortId(DailyReportFile file) {
    final source = (file.runId ?? file.id).replaceAll('-', '').trim();
    if (source.isEmpty)
      return FlipperL10n.current.dailyReportFilesReportFallback;
    return source.length <= 8 ? source : source.substring(0, 8);
  }

  static String? _categoryLabel(DailyReportFile file) {
    if ((file.fileName ?? '').toLowerCase().contains('merged')) {
      return FlipperL10n.current.dailyReportFilesMergedWorkbook;
    }
    return null;
  }

  static bool _isNew(DailyReportFile file) {
    final created = file.createdAt;
    if (created == null) return false;
    return DateTime.now().difference(created.toLocal()).inHours < 24;
  }

  static TextStyle _metaStyle(BuildContext context, {bool strong = false}) {
    return GoogleFonts.outfit(
      color: _kTextMuted,
      fontSize: 13,
      fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
    );
  }
}

class _Dot extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Text(
      '•',
      style: GoogleFonts.outfit(
        color: _kTextMuted,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _NewPill extends StatelessWidget {
  const _NewPill({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: compact ? 24 : 28,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _kGreen,
        borderRadius: BorderRadius.circular(compact ? 4 : 16),
      ),
      child: Text(
        context.flipperL10n.dailyReportFilesNew.toUpperCase(),
        style: GoogleFonts.outfit(
          color: Colors.white,
          fontSize: compact ? 11 : 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.ready});

  final bool ready;

  @override
  Widget build(BuildContext context) {
    final color = ready ? _kGreen : _kTextMuted;
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: ready ? _kGreenSoft : _kSurfaceAlt,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(
            ready
                ? context.flipperL10n.dailyReportFilesReady
                : context.flipperL10n.dailyReportFilesPending,
            style: GoogleFonts.outfit(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewOverlay extends StatelessWidget {
  const _PreviewOverlay({
    required this.file,
    required this.previewFuture,
    required this.onClose,
    required this.onDownload,
    this.onShare,
  });

  final DailyReportFile file;
  final Future<DailyReportPreviewResponse> previewFuture;
  final VoidCallback onClose;
  final VoidCallback? onDownload;
  final VoidCallback? onShare;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final panelWidth = width < 900 ? width : math.min(860.0, width * .47);

    return Positioned.fill(
      child: Row(
        children: [
          if (width >= 900)
            Expanded(
              child: GestureDetector(
                onTap: onClose,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
                  child: Container(color: Colors.black.withValues(alpha: .34)),
                ),
              ),
            ),
          SizedBox(
            width: panelWidth,
            child: _PreviewPanel(
              file: file,
              previewFuture: previewFuture,
              onClose: onClose,
              onDownload: onDownload,
              onShare: onShare,
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewPanel extends StatelessWidget {
  const _PreviewPanel({
    required this.file,
    required this.previewFuture,
    required this.onClose,
    required this.onDownload,
    this.onShare,
  });

  final DailyReportFile file;
  final Future<DailyReportPreviewResponse> previewFuture;
  final VoidCallback onClose;
  final VoidCallback? onDownload;
  final VoidCallback? onShare;

  static final _day = DateFormat('MMM dd, yyyy');
  static final _time = DateFormat.jm();

  @override
  Widget build(BuildContext context) {
    final created = file.createdAt?.toLocal();
    final meta = created == null
        ? context.flipperL10n.dailyReportFilesReportFile.toUpperCase()
        : '${_day.format(created).toUpperCase()} · ${_time.format(created)}';

    return Material(
      color: Colors.white,
      child: Column(
        children: [
          Container(
            height: 98,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: _kBorder)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: context.flipperL10n.dailyReportFilesClosePreview,
                  onPressed: onClose,
                  icon: DashboardQuickAccessSvgs.assetIcon(
                    DashboardQuickAccessSvgs.x,
                    size: 22,
                    color: _kTextPrimary,
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          color: _kTextMuted,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 3,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _FileRow._displayName(file),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          color: _kTextPrimary,
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                          height: 1.05,
                        ),
                      ),
                    ],
                  ),
                ),
                _PreviewIconButton(
                  icon: DashboardQuickAccessSvgs.share,
                  tooltip: context.flipperL10n.dailyReportFilesShare,
                  onTap: onShare,
                ),
                const SizedBox(width: 10),
                _PreviewDownloadButton(onTap: onDownload),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<DailyReportPreviewResponse>(
              future: previewFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError || !snapshot.hasData) {
                  return _PreviewError(
                    message:
                        snapshot.error?.toString() ??
                        context.flipperL10n.dailyReportFilesPreviewLoadFailed,
                  );
                }
                return _PreviewBody(file: file, preview: snapshot.data!);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewIconButton extends StatelessWidget {
  const _PreviewIconButton({
    required this.icon,
    required this.tooltip,
    this.onTap,
  });

  final String icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.45 : 1,
          child: Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _kBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .05),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Tooltip(
              message: tooltip,
              child: DashboardQuickAccessSvgs.assetIcon(
                icon,
                size: 21,
                color: _kTextPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewDownloadButton extends StatelessWidget {
  const _PreviewDownloadButton({required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // Brand blue with a white label (5.2:1); white on the teal was 2.1:1.
    return Material(
      color: PosTokens.blue,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DashboardQuickAccessSvgs.assetIcon(
                DashboardQuickAccessSvgs.download,
                size: 20,
                color: Colors.white,
              ),
              const SizedBox(width: 10),
              Text(
                context.flipperL10n.dailyReportFilesDownload,
                style: GoogleFonts.outfit(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreviewBody extends StatelessWidget {
  const _PreviewBody({required this.file, required this.preview});

  final DailyReportFile file;
  final DailyReportPreviewResponse preview;

  @override
  Widget build(BuildContext context) {
    final firstRows = math.max(0, preview.previewRows.length - 1);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PreviewStatsGrid(file: file, preview: preview),
          const SizedBox(height: 28),
          Row(
            children: [
              Text(
                context.flipperL10n.dailyReportFilesPreview.toUpperCase(),
                style: GoogleFonts.outfit(
                  color: _kTextMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 3,
                ),
              ),
              const Spacer(),
              Text(
                context.flipperL10n
                    .dailyReportFilesFirstRows(
                      '$firstRows',
                      NumberFormat.decimalPattern().format(preview.rows),
                    )
                    .toUpperCase(),
                style: GoogleFonts.outfit(
                  color: _kTextMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _SpreadsheetPreview(preview: preview),
          const SizedBox(height: 28),
          Text(
            context.flipperL10n.dailyReportFilesRawFilename.toUpperCase(),
            style: GoogleFonts.outfit(
              color: _kTextMuted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 3,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            height: 54,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: _kSurfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _kBorder),
            ),
            child: Text(
              preview.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.outfit(
                color: _kTextMuted,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewStatsGrid extends StatelessWidget {
  const _PreviewStatsGrid({required this.file, required this.preview});

  final DailyReportFile file;
  final DailyReportPreviewResponse preview;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final cells = [
      (
        l10n.dailyReportFilesStatFileId.toUpperCase(),
        preview.fileId.isEmpty ? _FileRow._shortId(file) : preview.fileId,
      ),
      (
        l10n.dailyReportFilesStatRows.toUpperCase(),
        NumberFormat.decimalPattern().format(preview.rows),
      ),
      (
        l10n.dailyReportFilesStatSize.toUpperCase(),
        _formatBytes(preview.sizeBytes),
      ),
      (
        l10n.dailyReportFilesStatStatus.toUpperCase(),
        _FileRow._isNew(file)
            ? l10n.dailyReportFilesNew
            : l10n.dailyReportFilesReady,
      ),
      (l10n.dailyReportFilesStatSheet.toUpperCase(), preview.sheetName),
      (l10n.dailyReportFilesStatFormat.toUpperCase(), preview.format),
    ];

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: cells.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisExtent: 94,
        ),
        itemBuilder: (context, index) {
          final cell = cells[index];
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              border: Border(
                right: (index + 1) % 3 == 0
                    ? BorderSide.none
                    : const BorderSide(color: _kBorder),
                bottom: index >= 3
                    ? BorderSide.none
                    : const BorderSide(color: _kBorder),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  cell.$1,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.outfit(
                    color: _kTextMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 2.4,
                    height: 1,
                  ),
                ),
                Text(
                  cell.$2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.outfit(
                    color: _kTextPrimary,
                    fontSize: 17,
                    height: 1,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SpreadsheetPreview extends StatelessWidget {
  const _SpreadsheetPreview({required this.preview});

  final DailyReportPreviewResponse preview;

  @override
  Widget build(BuildContext context) {
    final rows = preview.previewRows.isEmpty
        ? <List<String>>[
            [
              context.flipperL10n.dailyReportFilesColTime,
              context.flipperL10n.dailyReportFilesColReceipt,
              context.flipperL10n.dailyReportFilesColCashier,
              context.flipperL10n.items,
              context.flipperL10n.subtotal,
              context.flipperL10n.dailyReportFilesColTax,
              context.flipperL10n.dailyReportFilesColTotal,
            ],
          ]
        : preview.previewRows;
    final header = rows.first;
    final dataRows = rows.skip(1).take(7).toList(growable: false);
    final columnCount = math.max(7, header.length);
    final letters = List.generate(
      columnCount,
      (i) => String.fromCharCode(65 + i),
    );

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kBorder),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(780, 78.0 + (columnCount * 118.0)),
          child: Column(
            children: [
              SizedBox(
                height: 46,
                child: Row(
                  children: [
                    Container(
                      width: 160,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        border: Border(right: BorderSide(color: _kBorder)),
                      ),
                      child: Text(
                        preview.sheetName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          color: _kTextPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Container(
                      width: 50,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        border: Border(right: BorderSide(color: _kBorder)),
                      ),
                      child: Text(
                        '+',
                        style: GoogleFonts.outfit(
                          color: _kTextMuted,
                          fontSize: 20,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _SheetRow(
                rowNumber: '',
                values: letters,
                isLetterRow: true,
                columnCount: columnCount,
              ),
              _SheetRow(
                rowNumber: '',
                values: header,
                isHeader: true,
                columnCount: columnCount,
              ),
              for (var i = 0; i < dataRows.length; i++)
                _SheetRow(
                  rowNumber: '${i + 1}',
                  values: dataRows[i],
                  columnCount: columnCount,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.rowNumber,
    required this.values,
    required this.columnCount,
    this.isHeader = false,
    this.isLetterRow = false,
  });

  final String rowNumber;
  final List<String> values;
  final int columnCount;
  final bool isHeader;
  final bool isLetterRow;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: isLetterRow ? 30 : 46,
      child: Row(
        children: [
          Container(
            width: 46,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: _kSurfaceAlt,
              border: Border(
                top: BorderSide(color: _kBorder),
                right: BorderSide(color: _kBorder),
              ),
            ),
            child: Text(
              rowNumber,
              style: GoogleFonts.outfit(
                color: _kTextMuted,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          for (var i = 0; i < columnCount; i++)
            Container(
              width: 118,
              alignment: isHeader || isLetterRow
                  ? Alignment.centerLeft
                  : Alignment.centerRight,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: isLetterRow ? _kSurfaceAlt : Colors.white,
                border: const Border(
                  top: BorderSide(color: _kBorder),
                  right: BorderSide(color: _kBorder),
                ),
              ),
              child: Text(
                i < values.length ? values[i] : '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.outfit(
                  color: isLetterRow ? _kTextMuted : _kTextPrimary,
                  fontSize: isLetterRow ? 12 : 15,
                  fontWeight: isHeader ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PreviewError extends StatelessWidget {
  const _PreviewError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: GoogleFonts.outfit(
            color: _kTextMuted,
            fontSize: 15,
            height: 1.4,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb >= 10 ? 0 : 1)} KB';
  final mb = kb / 1024;
  return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.selectedCount,
    required this.busy,
    required this.busyAction,
    required this.onArchive,
    required this.onShare,
    required this.onDownload,
    required this.onMerge,
    required this.onClose,
  });

  final int selectedCount;
  final bool busy;
  final String? busyAction;
  final VoidCallback? onArchive;
  final VoidCallback? onShare;
  final VoidCallback? onDownload;
  final VoidCallback? onMerge;
  final VoidCallback onClose;

  static final _buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(8),
  );

  @override
  Widget build(BuildContext context) {
    final canMerge = selectedCount > 1 && onMerge != null;
    final barWidth = MediaQuery.sizeOf(context).width - 32;
    final mergeLabel = barWidth < 880
        ? context.flipperL10n.dailyReportFilesMerge
        : context.flipperL10n.dailyReportFilesMergeIntoOne;

    return Positioned(
      left: 16,
      right: 16,
      bottom: 20,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          elevation: 6,
          shadowColor: Colors.black.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          color: Colors.white,
          child: Container(
            width: math.min(barWidth, 960),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _kBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        NumberFormat.decimalPattern().format(selectedCount),
                        style: GoogleFonts.outfit(
                          color: _kTextPrimary,
                          fontSize: 24,
                          height: 1,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            context.flipperL10n.dailyReportFilesFilesSelected(
                              selectedCount,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: _kTextPrimary,
                              height: 1.2,
                            ),
                          ),
                          Text(
                            _selectedSizeLabel(selectedCount),
                            style: GoogleFonts.outfit(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: _kTextMuted,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            return SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minWidth: constraints.maxWidth,
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _SelectionBarButton(
                                      icon: DashboardQuickAccessSvgs.archive,
                                      label: context
                                          .flipperL10n
                                          .dailyReportFilesArchive,
                                      busy: busy && busyAction == 'archive',
                                      onPressed: busy ? null : onArchive,
                                    ),
                                    const SizedBox(width: 8),
                                    _SelectionBarButton(
                                      icon: DashboardQuickAccessSvgs.share,
                                      label: context
                                          .flipperL10n
                                          .dailyReportFilesShare,
                                      busy: busy && busyAction == 'share',
                                      onPressed: busy ? null : onShare,
                                    ),
                                    const SizedBox(width: 8),
                                    _SelectionBarButton(
                                      icon: DashboardQuickAccessSvgs.download,
                                      label: context
                                          .flipperL10n
                                          .dailyReportFilesDownload,
                                      busy: busy && busyAction == 'download',
                                      onPressed: busy ? null : onDownload,
                                    ),
                                    if (canMerge) ...[
                                      const SizedBox(width: 8),
                                      _SelectionBarButton(
                                        icon: DashboardQuickAccessSvgs.stack,
                                        label: mergeLabel,
                                        filled: true,
                                        busy: busy && busyAction == 'merge',
                                        onPressed: busy ? null : onMerge,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: context.flipperL10n.close,
                        onPressed: busy ? null : onClose,
                        icon: DashboardQuickAccessSvgs.assetIcon(
                          DashboardQuickAccessSvgs.x,
                          size: 20,
                          color: _kTextMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: _kBorder,
                    color: _kBlue,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _selectedSizeLabel(int count) {
    final kb = count * 220;
    if (kb < 1024) return '$kb KB';
    final mb = kb / 1024;
    return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
  }
}

class _SelectionBarButton extends StatelessWidget {
  const _SelectionBarButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.filled = false,
    this.busy = false,
  });

  final String icon;
  final String label;
  final VoidCallback? onPressed;
  final bool filled;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final fg = filled ? Colors.white : _kTextPrimary;
    final iconWidget = busy
        ? SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: fg),
          )
        : DashboardQuickAccessSvgs.assetIcon(icon, size: 18, color: fg);

    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [iconWidget, const SizedBox(width: 8), Text(label)],
    );

    if (filled) {
      return FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: _kBlue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: _kBlue.withValues(alpha: 0.5),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          minimumSize: const Size(0, 40),
          shape: _SelectionBar._buttonShape,
          textStyle: GoogleFonts.outfit(
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        child: child,
      );
    }

    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: _kTextPrimary,
        side: const BorderSide(color: _kBorder),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        minimumSize: const Size(0, 40),
        shape: _SelectionBar._buttonShape,
        textStyle: GoogleFonts.outfit(
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
      child: child,
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.title,
    required this.message,
    required this.primaryLabel,
    required this.onPrimary,
  });

  final String title;
  final String message;
  final String primaryLabel;
  final VoidCallback onPrimary;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _kBorder),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.fileExcel,
                  size: 64,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                title,
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(
                  fontWeight: FontWeight.w700,
                  fontSize: 20,
                  color: _kTextPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  height: 1.38,
                  color: _kTextMuted,
                ),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: onPrimary,
                style: FilledButton.styleFrom(
                  backgroundColor: _kBlue,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: DashboardQuickAccessSvgs.assetIcon(
                  DashboardQuickAccessSvgs.refresh,
                  size: 18,
                  color: Colors.white,
                ),
                label: Text(
                  primaryLabel,
                  style: GoogleFonts.outfit(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
