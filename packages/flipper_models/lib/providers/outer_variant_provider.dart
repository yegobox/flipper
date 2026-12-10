// flipper_models/providers/outer_variant_provider.dart

import 'dart:async';
import 'dart:math' as math;
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/perf/ui_stall_watchdog.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flipper_models/providers/scan_mode_provider.dart';
import 'package:flipper_models/services/hotel_room_rra_service.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart';
import 'package:flipper_models/sync/utils/pos_catalog_tax_ty_cds.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

export 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart'
    show PosStockFilter;

part 'outer_variant_provider.g.dart';

/// The stock view the POS grid is showing. Starts on in-stock items every
/// session; a search always lists everything regardless (see [PosStockFilter]).
@Riverpod(keepAlive: true)
class PosCatalogStockFilter extends _$PosCatalogStockFilter {
  @override
  PosStockFilter build() => PosStockFilter.inStock;

  void set(PosStockFilter filter) => state = filter;
}

/// The POS grid's stock-filtered catalogs for [branchId].
///
/// Every other screen (inventory, purchase mapping, pickers) reads the
/// unfiltered `outerVariantsProvider(branchId)`, so anything that edits the
/// catalog in place — add, delete, refresh — has to reach these too, or the
/// POS keeps showing what the unfiltered catalog already changed.
List<OuterVariantsProvider> posStockFilteredCatalogs(String branchId) => [
  for (final filter in PosStockFilter.values)
    if (filter != PosStockFilter.all)
      outerVariantsProvider(branchId, stockFilter: filter),
];

/// What the POS grid was showing before a search started.
class _PaintedCatalog {
  _PaintedCatalog({
    required this.search,
    required this.pages,
    required this.firstPage,
    required this.lastPage,
    required this.viewPage,
    required this.totalCount,
  });

  final String search;
  final Map<int, List<Variant>> pages;
  final int firstPage;
  final int lastPage;
  final int? viewPage;
  final int? totalCount;

  /// Catalog edits (add, delete) made while the search was pending, applied
  /// to these pages if they are put back.
  final edits = <void Function()>[];
}

@riverpod
class OuterVariants extends _$OuterVariants {
  /// In-memory pages `[firstCachedPage … lastCachedPage]`; oldest dropped when
  /// count exceeds [_maxCachedPages] so scroll "load more" cannot grow without bound.
  final Map<int, List<Variant>> _pageCache = {};
  int _firstCachedPage = 0;
  int _lastCachedPage = -1;

  /// Resident variants the page cache may hold. The cache evicts by page, but
  /// the page allowance is derived from this budget, so a large monitor asking
  /// for a 60-row page does not multiply what stays in memory — it just keeps
  /// fewer pages of it.
  static const int _maxCachedItems = 180;

  /// Never drop below the working set the page bar prefetches: current page
  /// plus its two neighbours.
  static const int _minCachedPages = 3;
  static const int _maxCachedPagesCap = 10;

  int get _maxCachedPages {
    final ipp = _itemsPerPage;
    if (ipp == null || ipp <= 0) return _maxCachedPagesCap;
    return (_maxCachedItems ~/ ipp).clamp(_minCachedPages, _maxCachedPagesCap);
  }

  String _currentSearch = '';
  int _searchGeneration = 0;

  /// Held while a search query runs; see [_applySearchQuery].
  Completer<void>? _searchSlot;

  /// A search that timed out but whose query is still running. At most one
  /// is let go of: a second timeout keeps the slot until its query ends.
  Future<void>? _orphanedSearch;

  /// The page cache as last painted, kept while a search is pending so a
  /// search that times out can put it back. Null when nothing is pending.
  _PaintedCatalog? _beforeSearch;

  /// How long a search may take before the grid stops waiting for it.
  @visibleForTesting
  static Duration searchTimeout = const Duration(seconds: 8);

  /// Non-null while the user is driving the explicit page bar: state then shows
  /// exactly that page instead of every cached page flattened together.
  int? _viewPage;

  /// Bumped whenever the page cache is thrown away (build/search/refresh) so an
  /// in-flight page fetch or prefetch cannot land on top of newer data.
  int _cacheGeneration = 0;

  /// Bumped on every page-bar tap; only the newest tap is allowed to paint.
  int _pageRequestGeneration = 0;

  /// Fetches in flight per page (taps + prefetch), so a double tap or a tap
  /// racing its own prefetch shares one query instead of issuing two.
  final Map<int, Future<PagedVariants>> _inFlightPages = {};
  int? _totalCount;
  int? _itemsPerPage;

  /// Rows the stock filter hid on the last unsearched fetch; null when this
  /// catalog is unfiltered or has not fetched yet.
  int? _stockFilteredOut;

  /// True when a stored preference owns the page size; auto-fit then never
  /// overrides what the user asked for.
  bool _itemsPerPageLocked = false;

  /// Bumped on every [setItemsPerPage] so a slow resize cannot commit its page
  /// on top of a newer one.
  int _resizeGeneration = 0;
  bool _isVatEnabled = false;

  /// The branch's hotel-room items and everything on their products (see
  /// [HotelRoomRraService.posHiddenVariantIds]). Rooms are registered as RRA
  /// service variants so a folio can bill them, but they are sold at the
  /// front desk and must never appear as tiles on the POS grid.
  List<String> _posHiddenVariantIds = const [];

  /// Bounds for the height-driven page size, so a freak measurement cannot ask
  /// for a 2-item or a 500-item page.
  static const int minAutoPageSize = 8;
  static const int maxAutoPageSize = 60;

  List<Variant> _flattenContiguousPages() {
    if (_pageCache.isEmpty) return [];
    final keys = _pageCache.keys.toList()..sort();
    final out = <Variant>[];
    for (final k in keys) {
      out.addAll(_pageCache[k]!);
    }
    return out;
  }

  /// What the UI should show right now: a single page in page-bar mode, the
  /// whole contiguous cache in scroll ("load more") mode.
  List<Variant> _currentView() {
    final page = _viewPage;
    if (page != null) {
      return List<Variant>.from(_pageCache[page] ?? const <Variant>[]);
    }
    return _flattenContiguousPages();
  }

  /// Drops the pages furthest from [anchor] so jumping around the page bar keeps
  /// the neighbourhood the user is actually browsing hot.
  void _evictPagesFarFrom(int anchor) {
    while (_pageCache.length > _maxCachedPages) {
      final farthest = _pageCache.keys.reduce(
        (a, b) => (a - anchor).abs() >= (b - anchor).abs() ? a : b,
      );
      _pageCache.remove(farthest);
      talker.info(
        'OuterVariants: evicted page $farthest from cache '
        '(max $_maxCachedPages pages in memory)',
      );
    }
  }

  void _repackFromFlatList(List<Variant> flat) {
    _pageCache.clear();
    final ipp = _itemsPerPage;
    if (ipp == null || ipp <= 0 || flat.isEmpty) {
      _firstCachedPage = 0;
      _lastCachedPage = -1;
      return;
    }
    for (var i = 0; i < flat.length; i += ipp) {
      final pageIdx = i ~/ ipp;
      _pageCache[pageIdx] = flat.sublist(i, math.min(i + ipp, flat.length));
    }
    _firstCachedPage = _pageCache.keys.reduce(math.min);
    _lastCachedPage = _pageCache.keys.reduce(math.max);
  }

  void _syncBoundsFromCache() {
    if (_pageCache.isEmpty) {
      _firstCachedPage = 0;
      _lastCachedPage = -1;
    } else {
      _firstCachedPage = _pageCache.keys.reduce(math.min);
      _lastCachedPage = _pageCache.keys.reduce(math.max);
    }
  }

  @override
  FutureOr<List<Variant>> build(
    String branchId, {
    PosStockFilter stockFilter = PosStockFilter.all,
  }) async {
    ref.keepAlive();

    // Initialize itemsPerPage once. Use a smaller default for better performance
    final int _defaultPageSize = 15; // Reduced from 20 for better performance
    const int _maxPageSize = 50; // Reduced max from 100
    final int? prefIpp = ProxyService.box.itemPerPage();
    final bool prefWins =
        prefIpp != null && prefIpp > 0 && prefIpp <= _maxPageSize;
    _itemsPerPageLocked = prefWins;
    _itemsPerPage ??= prefWins ? prefIpp : _defaultPageSize;
    talker.info(
      'OuterVariants: itemsPerPage=${_itemsPerPage ?? 'null'} '
      '(pref=${prefIpp ?? 'null'}, default=$_defaultPageSize, max=$_maxPageSize)',
    );

    // VAT regime MUST follow the branch this provider is displaying, not the
    // ambient getBranchId(). ebmVatEnabledProvider reads getBranchId() and is
    // keepAlive, so after a branch switch the catalog would keep the previous
    // branch's tax-code set — filtering out items (e.g. cross-VAT transfers)
    // that are correctly coded for THIS branch. Resolve VAT for [branchId].
    _isVatEnabled = await _resolveBranchVatEnabled(branchId);
    _posHiddenVariantIds = await HotelRoomRraService.posHiddenVariantIds(
      branchId,
    );

    _currentSearch = ref.read(searchStringProvider);
    _beforeSearch = null;

    ref.listen(searchStringProvider, (previous, next) {
      if (next == _currentSearch) return;
      unawaited(_applySearchQuery(next));
    });

    const int fetchPageIndex = 0;

    // First page + no search: Ditto may still be pulling from the mesh after
    // app start. A single empty success would cache forever unless we retry.
    final PagedVariants paged;
    if (fetchPageIndex == 0 && _currentSearch.isEmpty && branchId.isNotEmpty) {
      paged = await _fetchVariantsWithColdStartGrace(branchId);
    } else {
      paged = await _fetchVariants(branchId, fetchPageIndex, _currentSearch);
    }
    _totalCount = paged.totalCount;

    _resetPageCache();
    _pageCache[0] = List<Variant>.from(paged.variants);
    _firstCachedPage = 0;
    _lastCachedPage = 0;

    return _flattenContiguousPages();
  }

  /// VAT status for the branch being displayed (local-first; one remote retry
  /// only if the branch has no local EBM row yet). Keeps the catalog's tax-code
  /// filter aligned with [branchId] rather than the ambient current branch.
  Future<bool> _resolveBranchVatEnabled(String branchId) async {
    if (branchId.isEmpty) return false;
    // No row or a failed lookup is "unknown", never "VAT off": reading it as
    // off lists only tax code D items, and a VAT shop would sell D. For the
    // branch in use the cached flag stands in.
    bool cachedOrOff() => branchId == ProxyService.box.getBranchId()
        ? ProxyService.box.vatEnabled()
        : false;
    try {
      var ebm = await ProxyService.strategy.ebm(
        branchId: branchId,
        fetchRemote: false,
      );
      ebm ??= await ProxyService.strategy.ebm(
        branchId: branchId,
        fetchRemote: true,
      );
      return ebm == null ? cachedOrOff() : ebm.vatEnabled == true;
    } catch (e) {
      talker.warning('OuterVariants: VAT lookup failed for $branchId: $e');
      return cachedOrOff();
    }
  }

  /// Search updates without re-running [build] (keeps current grid visible).
  ///
  /// One search query runs at a time: each is its own isolate on a slow till,
  /// and stacking one per keystroke is how a typist queues seconds of work. A
  /// term typed meanwhile waits, and only the newest of those runs. A query
  /// that never answers gives up after [searchTimeout] and puts back the
  /// grid, term and pages it replaced, so the search can never spin forever
  /// and scrolling keeps paging what is on screen.
  ///
  /// The timed-out query itself cannot be stopped. One is let go so the next
  /// term can run; if a second one times out while the first is still
  /// running, it keeps the slot until it ends, so no more than two queries
  /// ever run at once. A term waiting behind it gives up after
  /// [searchTimeout] too, like a query that never answers.
  Future<void> _applySearchQuery(String searchString) async {
    final generation = ++_searchGeneration;
    // Only the first of a run of pending terms sees what is painted.
    _beforeSearch ??= _PaintedCatalog(
      search: _currentSearch,
      pages: Map.of(_pageCache),
      firstPage: _firstCachedPage,
      lastPage: _lastCachedPage,
      viewPage: _viewPage,
      totalCount: _totalCount,
    );
    _currentSearch = searchString;
    _resetPageCache();
    _firstCachedPage = 0;
    _lastCachedPage = -1;

    final bool slotFree;
    try {
      slotFree = await _waitForSearchSlot(generation).timeout(searchTimeout);
    } on TimeoutException {
      if (generation != _searchGeneration) return;
      _reportSearchTimeout(waitedForSlot: true);
      _restoreBeforeSearch();
      return;
    }
    if (!slotFree) return;
    final slot = _searchSlot = Completer<void>();
    var keepSlot = false;

    // Tracked without the timeout: the op, and its kill marker, last as long
    // as the query really runs, not just as long as the grid waits for it.
    final query = PerfOpTrail.instance.track(
      'pos_search',
      () => _fetchVariants(branchId, 0, searchString),
      critical: true,
    );
    try {
      final paged = await query.timeout(searchTimeout);
      if (generation != _searchGeneration) return;

      _beforeSearch = null;
      _totalCount = paged.totalCount;
      _pageCache[0] = List<Variant>.from(paged.variants);
      _firstCachedPage = 0;
      _lastCachedPage = 0;
      state = AsyncValue.data(_currentView());
    } on TimeoutException {
      _reportSearchTimeout(waitedForSlot: false);
      // A newer term is waiting and owns the cache now.
      if (generation == _searchGeneration) _restoreBeforeSearch();

      final ended = query.then<void>((_) {}, onError: (Object _) {});
      if (_orphanedSearch == null) {
        _orphanedSearch = ended;
        unawaited(
          ended.whenComplete(() {
            if (identical(_orphanedSearch, ended)) _orphanedSearch = null;
          }),
        );
      } else {
        keepSlot = true;
        unawaited(ended.whenComplete(() => _releaseSearchSlot(slot)));
      }
    } catch (error, stackTrace) {
      if (generation != _searchGeneration) return;
      _beforeSearch = null;
      state = AsyncValue.error(error, stackTrace);
    } finally {
      if (!keepSlot) _releaseSearchSlot(slot);
    }
  }

  /// True once no query holds the slot; false when a newer term took over
  /// while waiting.
  Future<bool> _waitForSearchSlot(int generation) async {
    while (_searchSlot != null) {
      await _searchSlot!.future;
      if (generation != _searchGeneration) return false;
    }
    return true;
  }

  void _reportSearchTimeout({required bool waitedForSlot}) {
    talker.warning(
      'OuterVariants: search gave up after ${searchTimeout.inSeconds}s'
      '${waitedForSlot ? ' waiting for an earlier query' : ''}',
    );
    PerfOpTrail.instance.report('search_timeout', {
      'timeout_ms': searchTimeout.inMilliseconds,
      'waited_for_slot': waitedForSlot,
      'recent': PerfOpTrail.instance.recent().join(', '),
    });
  }

  void _releaseSearchSlot(Completer<void> slot) {
    if (identical(_searchSlot, slot)) _searchSlot = null;
    if (!slot.isCompleted) slot.complete();
  }

  /// Puts back what the grid showed before the pending search, so paging and
  /// the total keep describing the rows on screen, and the search term with
  /// it, so the next keystroke (even the same term again) searches anew.
  void _restoreBeforeSearch() {
    final before = _beforeSearch;
    if (before == null || !ref.mounted) return;
    _beforeSearch = null;
    _currentSearch = before.search;
    // Page fetches started for the abandoned term must not land here.
    _inFlightPages.clear();
    _cacheGeneration++;
    _pageCache
      ..clear()
      ..addAll(before.pages);
    _firstCachedPage = before.firstPage;
    _lastCachedPage = before.lastPage;
    _viewPage = before.viewPage;
    _totalCount = before.totalCount;
    for (final edit in before.edits) {
      edit();
    }
    // A page fetched for the abandoned term may have been painted meanwhile.
    state = AsyncValue.data(_currentView());
    // Matches [_currentSearch], so this listener ignores it.
    ref.read(searchStringProvider.notifier).emitString(value: before.search);
  }

  /// Extra backoff after an empty first fetch so products appear on cold start
  /// without requiring the user to search or navigate away.
  Future<PagedVariants> _fetchVariantsWithColdStartGrace(
    String branchId,
  ) async {
    var paged = await _fetchVariants(branchId, 0, '', fetchRemote: true);
    if (_hasSyncedCatalog(paged)) return paged;

    const delays = <Duration>[
      Duration(milliseconds: 400),
      Duration(milliseconds: 900),
      Duration(milliseconds: 1500),
    ];
    for (final d in delays) {
      talker.info(
        'OuterVariants: first load empty, retry after ${d.inMilliseconds}ms '
        '(Ditto / cloud sync)',
      );
      await Future.delayed(d);
      paged = await _fetchVariants(branchId, 0, '', fetchRemote: true);
      if (_hasSyncedCatalog(paged)) break;
    }
    return paged;
  }

  /// An empty stock-filtered page is still a synced catalog when the filter
  /// hid rows — every item simply sits on the other side of the stock line,
  /// and retrying would only hold the grid on a spinner.
  bool _hasSyncedCatalog(PagedVariants paged) =>
      paged.variants.isNotEmpty || (paged.stockFilteredOut ?? 0) > 0;

  Future<PagedVariants> _fetchVariants(
    String branchId,
    int page,
    String searchString, {
    bool fetchRemote = false,
    bool countTotal = true,
    int? itemsPerPage,
  }) async {
    talker.info(
      'OuterVariants: _fetchVariants called (page=$page, itemsPerPage=${_itemsPerPage ?? 'null'}, searchString="$searchString")',
    );

    final taxTyCds = posCatalogTaxTyCds(vatEnabled: _isVatEnabled);
    final currentScanMode = ref.read(scanningModeProvider);
    talker.info(
      'OuterVariants: query branchId=$branchId vatEnabled=$_isVatEnabled '
      'taxTyCds=$taxTyCds search="$searchString"',
    );

    final paged = await ProxyService.getStrategy(Strategy.capella).variants(
      name: searchString.toLowerCase(),
      fetchRemote: fetchRemote,
      branchId: branchId,
      page: page,
      itemsPerPage: itemsPerPage ?? _itemsPerPage!,
      taxTyCds: taxTyCds,
      scanMode: currentScanMode,
      countTotal: countTotal,
      // variants() ignores this while searching, so a search still finds a
      // sold-out product.
      inStock: stockFilter.inStockArg,
      excludeVariantIds: _posHiddenVariantIds,
    );

    talker.info(
      'OuterVariants: _fetchVariants returned ${paged.variants.length} items (totalCount=${paged.totalCount ?? 'null'})',
    );
    // A search bypasses the filter and reports nothing here; keep the last
    // unsearched figure for when the search is cleared.
    if (searchString.trim().isEmpty) _stockFilteredOut = paged.stockFilteredOut;

    return paged;
  }

  /// Loads the next page of variants for pagination.
  Future<void> loadMore() async {
    // The grid still shows the catalog from before a pending search, but the
    // cache already belongs to the new term: paging now would paint its rows
    // under the old total. The search settling repaints anyway.
    if (_beforeSearch != null) return;
    // Scrolling past the end is a request for a continuous list, so leave
    // page-bar mode rather than appending a page nobody is looking at.
    _leavePagedMode();
    if (_totalCount == null ||
        (_lastCachedPage + 1) * _itemsPerPage! >= _totalCount!) {
      return;
    }

    final cacheGeneration = _cacheGeneration;
    final nextPage = _lastCachedPage + 1;
    // The total is known (checked above), so the next page needs no COUNT(*)
    // and, on the stock-filtered POS, no second walk of the whole catalog.
    final paged = await _fetchVariants(
      branchId,
      nextPage,
      _currentSearch,
      countTotal: false,
    );
    // A search, refresh or restore replaced the cache meanwhile.
    if (cacheGeneration != _cacheGeneration) return;
    _pageCache[nextPage] = List<Variant>.from(paged.variants);
    _lastCachedPage = nextPage;

    while (_pageCache.length > _maxCachedPages) {
      final first = _pageCache.keys.reduce(math.min);
      _pageCache.remove(first);
      talker.info(
        'OuterVariants: evicted page $first from cache '
        '(max $_maxCachedPages pages in memory)',
      );
    }
    _syncBoundsFromCache();

    state = AsyncValue.data(_currentView());
  }

  /// Method to be called when VAT settings change to force a full refresh.
  Future<void> resetForVatChange() async {
    // Refresh VAT status from EBM
    _isVatEnabled = await getVatEnabledFromEbm();
    ref.invalidateSelf();
  }

  /// Method to force a full refresh of variants (e.g., after adding new products).
  ///
  /// Deliberately a plain local read, not [_fetchVariantsWithColdStartGrace]:
  /// every caller runs this straight after a local write, so the rows are
  /// already in the local store. The grace path passes `fetchRemote: true` and,
  /// on an empty result, sleeps through its own 400/900/1500ms backoff *and*
  /// `variants()`'s inner 2s/3.5s/5s backoff — up to ~34s of retry loops on a
  /// machine still busy finishing the save. Cold start is still covered by
  /// [build], which callers reach via `ref.invalidate`.
  ///
  /// Takes a search generation so an in-flight [_applySearchQuery] cannot land
  /// on top of this refresh (or vice versa) and resurrect stale filtered rows.
  Future<void> refresh() async {
    final generation = ++_searchGeneration;
    // A room registered since the last load must not surface on this refresh.
    _posHiddenVariantIds = await HotelRoomRraService.posHiddenVariantIds(
      branchId,
    );
    final paged = await _fetchVariants(branchId, 0, '');
    if (generation != _searchGeneration) return;
    _currentSearch = '';
    _beforeSearch = null;
    _totalCount = paged.totalCount;
    _resetPageCache();
    _pageCache[0] = List<Variant>.from(paged.variants);
    _firstCachedPage = 0;
    _lastCachedPage = 0;
    state = AsyncValue.data(_currentView());
  }

  /// Switches back to the continuous ("load more") view, keeping the cached
  /// pages that sit in one unbroken run around the page being shown so the
  /// flattened list has no holes in it.
  void _leavePagedMode() {
    final anchor = _viewPage;
    if (anchor == null) return;
    _viewPage = null;

    // Only pages *after* the anchor are kept: prepending earlier pages would
    // shove the list the user is looking at down the screen.
    final low = anchor;
    var high = anchor;
    while (_pageCache.containsKey(high + 1)) {
      high++;
    }
    _pageCache.removeWhere((page, _) => page < low || page > high);
    _syncBoundsFromCache();
  }

  /// Clears every cached page and leaves page-bar mode, invalidating any fetch
  /// or prefetch still in flight.
  void _resetPageCache() {
    _pageCache.clear();
    _inFlightPages.clear();
    _viewPage = null;
    _cacheGeneration++;
  }

  /// Add newly created variants to the provider without full reload.
  void addVariants(List<Variant> newVariants) {
    if (newVariants.isEmpty || state.value == null) return;
    if (_deferWhileSearching(() => addVariants(newVariants))) return;

    // Get IDs of new/updated variants
    final newVariantIds = newVariants.map((v) => v.id).toSet();

    // A stock-filtered catalog keeps only the rows its filter would list, so
    // an edit that moves a variant across the stock line drops it here. Save
    // callbacks do not always attach stock, and a variant whose stock is not
    // known is kept rather than guessed away — its tile still shows the live
    // quantity. While searching the filter is off, so everything goes in.
    final wantInStock = _currentSearch.trim().isEmpty
        ? stockFilter.inStockArg
        : null;
    final incoming = wantInStock == null
        ? newVariants
        : newVariants.where((v) {
            // A service keeps no stock and is always sellable.
            if (isServiceItemType(v.itemTyCd)) return wantInStock;
            final qty = v.stock?.currentStock;
            return qty == null || posTileHasStock(qty) == wantInStock;
          }).toList();

    final existingFlat = _pageCache.isEmpty
        ? List<Variant>.from(state.value!)
        : _flattenContiguousPages();

    // Filter out existing variants that match the new IDs to prevent duplicates
    final filteredExisting = existingFlat
        .where((v) => !newVariantIds.contains(v.id))
        .toList();

    // Prepend the new/updated variants to the list
    var newList = [...incoming, ...filteredExisting];
    final ipp = _itemsPerPage ?? 15;
    final maxItems = _maxCachedPages * ipp;
    if (newList.length > maxItems) {
      newList = newList.sublist(0, maxItems);
    }
    _repackFromFlatList(newList);
    // The repack renumbers pages from 0 and the new rows sit at the top, so a
    // page-bar view has to follow them back to the first page.
    if (_viewPage != null) _viewPage = 0;
    state = AsyncValue.data(_currentView());
  }

  /// While a search is pending the cache is the new term's (empty until it
  /// answers) and the grid still shows the saved catalog, so an edit would
  /// land on neither. The search answering reads the store, edit included;
  /// a timeout puts the saved catalog back and replays [edit] onto it.
  bool _deferWhileSearching(void Function() edit) {
    final pending = _beforeSearch;
    if (pending == null) return false;
    pending.edits.add(edit);
    return true;
  }

  /// The count behind "x of y products" and the page bar. Only a filter change
  /// re-runs the COUNT(*), so a delete has to keep it honest itself or the
  /// total stays one too high for the rest of the session.
  void _dropOneFromTotal() {
    final total = _totalCount;
    if (total != null && total > 0) _totalCount = total - 1;
  }

  /// Removes a variant from the state.
  void removeVariantById(String variantId) {
    if (state.value == null) return;
    if (_deferWhileSearching(() => removeVariantById(variantId))) return;
    if (_pageCache.isEmpty) {
      final existing = state.value!;
      final newList = existing.where((v) => v.id != variantId).toList();
      // Nothing matched: the variant was already gone, so the total stands.
      if (newList.length != existing.length) _dropOneFromTotal();
      if (newList.isEmpty) {
        _firstCachedPage = 0;
        _lastCachedPage = -1;
        state = AsyncValue.data([]);
        return;
      }
      _repackFromFlatList(newList);
      state = AsyncValue.data(_currentView());
      return;
    }
    var removed = false;
    final keys = _pageCache.keys.toList();
    for (final k in keys) {
      final chunk = _pageCache[k];
      if (chunk == null) continue;
      final kept = chunk.where((v) => v.id != variantId).toList();
      // An id lives on one page, so this can only fire once — and never at all
      // when the variant was not cached, which must leave the total alone.
      if (kept.length != chunk.length) removed = true;
      _pageCache[k] = kept;
      if (kept.isEmpty) {
        _pageCache.remove(k);
      }
    }
    if (removed) _dropOneFromTotal();
    _syncBoundsFromCache();
    // Removing the last row of the visible page drops that page from the cache
    // entirely; leaving _viewPage on the missing key painted an empty grid even
    // though other cached pages still hold variants.
    final view = _viewPage;
    if (view != null &&
        !_pageCache.containsKey(view) &&
        _pageCache.isNotEmpty) {
      final keys = _pageCache.keys.toList()..sort();
      _viewPage = keys.lastWhere((k) => k < view, orElse: () => keys.first);
    }
    state = AsyncValue.data(_currentView());
  }

  /// Saves stock data to cache.

  /// Switches the visible page. A page still in [_pageCache] swaps in
  /// synchronously — no query, no await — so re-visiting a page the user has
  /// already seen is instant; only a cold page hits the store.
  ///
  /// Returns false only when the page could not be loaded — the grid then still
  /// shows the previous page, so the caller must put its own page selection back
  /// rather than leave the page bar pointing at rows that were never loaded.
  /// A tap that was superseded (a newer tap, or a cache reset) returns true:
  /// nothing failed, and whoever superseded it owns the view.
  Future<bool> fetchPage(int page) async {
    if (page < 0) return false;
    final requestGeneration = ++_pageRequestGeneration;
    final cacheGeneration = _cacheGeneration;

    if (_pageCache.containsKey(page)) {
      _viewPage = page;
      _syncBoundsFromCache();
      state = AsyncValue.data(_currentView());
      return true;
    }

    final PagedVariants paged;
    try {
      paged = await _fetchPageOnce(
        page,
        // The total only changes when the filter changes, and that path clears
        // the cache — so skip the COUNT(*) scan on every page hop.
        countTotal: _totalCount == null,
      );
    } catch (e) {
      talker.warning('OuterVariants: page $page fetch failed: $e');
      return false;
    }
    if (cacheGeneration != _cacheGeneration) return true;

    _pageCache[page] = List<Variant>.from(paged.variants);
    // A newer tap already won: keep the page for later, but do not paint it.
    if (requestGeneration != _pageRequestGeneration) {
      _evictPagesFarFrom(_viewPage ?? page);
      _syncBoundsFromCache();
      return true;
    }
    if (paged.totalCount != null) _totalCount = paged.totalCount;
    _viewPage = page;
    _evictPagesFarFrom(page);
    _syncBoundsFromCache();
    state = AsyncValue.data(_currentView());
    return true;
  }

  /// Resizes the page to [value] rows — the catalog grid measures how many
  /// whole rows its viewport holds, so a tall window shows a full screen of
  /// products instead of leaving blank rows under a 15-item page.
  ///
  /// The new page is fetched *before* anything on screen changes, so a failed
  /// or superseded resize leaves the current page exactly as it was.
  Future<void> setItemsPerPage(int value) async {
    if (_itemsPerPageLocked) return;
    final next = value.clamp(minAutoPageSize, maxAutoPageSize);
    final current = _itemsPerPage;
    // Before [build] has picked a size there is nothing to resize; it will use
    // the measured value on its own once the UI asks again.
    if (current == null || current == next) return;

    final resizeGeneration = ++_resizeGeneration;
    final searchGeneration = _searchGeneration;
    final cacheGeneration = _cacheGeneration;

    // Keep the user near the rows they were looking at: the first item of the
    // page on screen decides which page holds it under the new size. Scroll
    // ("load more") mode has no single page to anchor to, so it restarts at 0.
    final wasPaged = _viewPage != null;
    final targetPage = wasPaged ? (_viewPage! * current) ~/ next : 0;

    final PagedVariants paged;
    try {
      paged = await _fetchVariants(
        branchId,
        targetPage,
        _currentSearch,
        itemsPerPage: next,
        countTotal: _totalCount == null,
      );
    } catch (e) {
      talker.warning('OuterVariants: resize to $next items/page failed: $e');
      return;
    }

    // A newer resize, a search, or a cache reset owns the view now.
    if (resizeGeneration != _resizeGeneration ||
        searchGeneration != _searchGeneration ||
        cacheGeneration != _cacheGeneration) {
      return;
    }

    _itemsPerPage = next;
    // Every cached page is sliced at the old size, so none of them survive.
    _resetPageCache();
    _pageRequestGeneration++;
    if (paged.totalCount != null) _totalCount = paged.totalCount;
    _pageCache[targetPage] = List<Variant>.from(paged.variants);
    _viewPage = wasPaged ? targetPage : null;
    _syncBoundsFromCache();
    talker.info(
      'OuterVariants: itemsPerPage -> $next (page $targetPage, '
      '${paged.variants.length} items)',
    );
    state = AsyncValue.data(_currentView());
  }

  /// Warms a page in the background without touching what is on screen, so the
  /// next/previous tap resolves from cache.
  Future<void> prefetchPage(int page) async {
    if (page < 0) return;
    if (_pageCache.containsKey(page) || _inFlightPages.containsKey(page))
      return;
    final total = _totalCount;
    if (total != null && page * itemsPerPage >= total) return;

    final cacheGeneration = _cacheGeneration;
    try {
      final paged = await _fetchPageOnce(page, countTotal: false);
      if (cacheGeneration != _cacheGeneration) return;
      if (paged.variants.isEmpty) return;
      _pageCache[page] = List<Variant>.from(paged.variants);
      _evictPagesFarFrom(_viewPage ?? page);
      _syncBoundsFromCache();
      // Deliberately no state emission: prefetching must not repaint the grid.
    } catch (e) {
      talker.warning('OuterVariants: prefetch of page $page failed: $e');
    }
  }

  /// One query per page at a time; callers arriving while it is running join it.
  Future<PagedVariants> _fetchPageOnce(int page, {required bool countTotal}) {
    final existing = _inFlightPages[page];
    if (existing != null) return existing;
    final future = _fetchVariants(
      branchId,
      page,
      _currentSearch,
      countTotal: countTotal,
    );
    _inFlightPages[page] = future;
    return future.whenComplete(() {
      if (identical(_inFlightPages[page], future)) _inFlightPages.remove(page);
    });
  }

  /// Whether [page] can be shown without a round trip.
  bool hasPageCached(int page) => _pageCache.containsKey(page);

  /// The page the page-bar is currently showing, or null in scroll mode.
  int? get viewPage => _viewPage;

  /// Return items for a given page (sliced from the locally cached variants).
  List<Variant> getPageItems(int page) {
    return List<Variant>.from(_pageCache[page] ?? const <Variant>[]);
  }

  int get itemsPerPage => _itemsPerPage ?? 10;

  int get loadedCount => state.value?.length ?? 0;

  int? get totalCount => _totalCount;

  /// True when the stock filter — not an empty catalog — is why this catalog
  /// lists nothing, so the grid can offer to show everything instead of
  /// claiming there are no products.
  bool get isEmptyByStockFilter =>
      _currentSearch.trim().isEmpty && (_stockFilteredOut ?? 0) > 0;

  /// Highest page index currently present in the page cache (0-based).
  int get currentPage => _lastCachedPage;

  /// Lowest page index currently held in memory (after evictions, can be > 0).
  int get firstCachedPage => _firstCachedPage;

  bool get hasMorePages =>
      _totalCount == null ||
      (_lastCachedPage + 1) * _itemsPerPage! < _totalCount!;

  /// Returns an estimate of total pages based on loaded items and whether
  /// there are more pages available. This is an estimate because the provider
  /// does not currently have access to the absolute total count from remote.
  /// Returns an estimate of total pages based on loaded items and whether
  /// there are more pages available. This is an estimate because the provider
  /// does not currently have access to the absolute total count from remote.
  int estimatedTotalPages() {
    if (_totalCount != null) {
      return (_totalCount! / itemsPerPage).ceil();
    }
    return 1;
  }

  /// Fetches all variants for the branch, bypassing pagination.
  /// Useful for data export (e.g., Excel).
  Future<List<Variant>> futureFetchAllVariants() async {
    final taxTyCds = posCatalogTaxTyCds(vatEnabled: _isVatEnabled);
    final currentScanMode = ref.read(scanningModeProvider);

    final paged = await ProxyService.getStrategy(Strategy.capella).variants(
      branchId: branchId,
      taxTyCds: taxTyCds,
      scanMode: currentScanMode,
      fetchRemote: true, // Ensure we have latest data for export
      excludeVariantIds: _posHiddenVariantIds,
    );

    return List<Variant>.from(paged.variants);
  }
}

// Products provider remains the same but with minor optimizations
@riverpod
class Products extends _$Products {
  bool _initialLoadComplete = false;

  @override
  FutureOr<List<Product>> build(String branchId) async {
    final searchString = ref.watch(searchStringProvider);
    final scanMode = ref.watch(scanningModeProvider);

    if (!scanMode && !_initialLoadComplete) {
      await loadProducts(searchString: searchString, scanMode: scanMode);
      _initialLoadComplete = true;
    }

    return state.value ?? [];
  }

  Future<void> loadProducts({
    required String searchString,
    required bool scanMode,
  }) async {
    try {
      List<Product> products = await ProxyService.strategy.productsFuture(
        branchId: branchId,
      );

      if (searchString.isNotEmpty) {
        final additionalProduct = await ProxyService.strategy.getProduct(
          name: searchString.toLowerCase(),
          branchId: ProxyService.box.getBranchId()!,
          businessId: ProxyService.box.getBusinessId()!,
        );

        if (additionalProduct != null) {
          products = [...products, additionalProduct];
        }
      }

      final matchingProducts = products
          .where(
            (product) =>
                product.name.toLowerCase().contains(searchString.toLowerCase()),
          )
          .toList();

      state = AsyncData(matchingProducts);

      if (matchingProducts.isNotEmpty) {
        _expandProduct(matchingProducts.first);
      } else if (searchString.isEmpty) {
        state = AsyncData(products);
      }
    } catch (error, stackTrace) {
      state = AsyncError(error, stackTrace);
    }
  }

  void _expandProduct(Product product) {
    state.whenData((currentData) {
      final updatedProducts = currentData.map((p) {
        p.searchMatch = p.id == product.id;
        return p;
      }).toList();

      const equality = ListEquality();
      if (!equality.equals(currentData, updatedProducts)) {
        state = AsyncData(updatedProducts);
      }
    });
  }

  void addProducts({required List<Product> products}) {
    final currentData = state.value ?? const <Product>[];
    state = AsyncData(mergeProductsById(currentData, products));
  }

  void deleteProduct(int productId) {
    state.whenData((currentData) {
      final updatedProducts = currentData
          .where((product) => product.id != productId)
          .toList();
      state = AsyncData(updatedProducts);
    });
  }
}

List<Product> mergeProductsById(
  List<Product> currentProducts,
  List<Product> incomingProducts,
) {
  final merged = <Product>[...currentProducts];
  for (final incoming in incomingProducts) {
    final existingIndex = merged.indexWhere(
      (product) => product.id == incoming.id,
    );
    if (existingIndex == -1) {
      merged.add(incoming);
    } else {
      merged[existingIndex] = incoming;
    }
  }
  return merged;
}
