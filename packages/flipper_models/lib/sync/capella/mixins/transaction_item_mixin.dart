import 'package:flipper_models/sync/utils/cart_line_doc_cache.dart';
import 'dart:async';

import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/sync/interfaces/transaction_item_interface.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/utils/transaction_item_flag_filters.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/proxy.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:talker/talker.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';

/// Prefer explicit `id` (UUID) over Ditto's auto-generated `_id`.
String? _dittoDocumentId(Map<String, dynamic> data) {
  final id = data['id']?.toString();
  if (id != null && id.isNotEmpty) return id;
  return data['_id']?.toString();
}

/// Parent sale link — camelCase and snake_case both appear in Ditto payloads.
String? _dittoTransactionIdLink(Map<String, dynamic> data) {
  final camel = data['transactionId']?.toString().trim();
  if (camel != null && camel.isNotEmpty) return camel;
  final snake = data['transaction_id']?.toString().trim();
  if (snake != null && snake.isNotEmpty) return snake;
  return null;
}

mixin CapellaTransactionItemMixin implements TransactionItemInterface {
  Repository get repository;
  Talker get talker;
  DittoService get dittoService => DittoService.instance;

  /// The Ditto instance; tests hand in a fake here (as the other Capella
  /// mixins do).
  dynamic get dittoHandle => dittoService.dittoInstance;

  @override
  Future<void> addTransactionItem({
    ITransaction? transaction,
    required bool partOfComposite,
    required DateTime lastTouched,
    required double discount,
    double? compositePrice,
    bool? doneWithTransaction,
    required double quantity,
    required double currentStock,
    Variant? variation,
    required double amountTotal,
    required String name,
    TransactionItem? item,
    required bool ignoreForReport,
  }) async {
    if (transaction == null) {
      throw ArgumentError('Transaction cannot be null.');
    }
    if (item == null && variation == null) {
      throw ArgumentError('Either `item` or `variation` must be provided.');
    }

    final capella = ProxyService.getStrategy(Strategy.capella);

    if (item != null) {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for addTransactionItem');
        return;
      }
      final docMap = await TransactionItemDittoAdapter.instance.toDittoDocument(
        item,
      );
      await ditto.store.execute(
        "INSERT INTO transaction_items DOCUMENTS (:doc)",
        arguments: {'doc': docMap},
      );
      cartLineDocCache.forget(item.transactionId ?? '');
      final lineTotal =
          item.totAmt?.toDouble() ??
          (item.price.toDouble() * item.qty.toDouble());
      await (capella as CapellaTransactionMixin)
          .dittoAdjustTransactionSubtotalByDelta(
            transactionId: transaction.id,
            delta: lineTotal,
          );
      return;
    }

    final v = variation!;
    final ok =
        await (capella as dynamic).saveTransactionItem(
              compositePrice: compositePrice,
              ignoreForReport: ignoreForReport,
              updatableQty: quantity,
              variation: v,
              doneWithTransaction: doneWithTransaction ?? false,
              amountTotal: amountTotal,
              customItem: false,
              pendingTransaction: transaction,
              invoiceNumber: null,
              currentStock: currentStock,
              useTransactionItemForQty: true,
              partOfComposite: partOfComposite,
              item: null,
              sarTyCd: null,
              updatePendingTransactionSubtotal: true,
            )
            as bool;
    if (!ok) {
      throw StateError('saveTransactionItem failed in addTransactionItem');
    }
  }

  @override
  Future<TransactionItem?> getTransactionItem({
    required String variantId,
    String? transactionId,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) return null;

      final conditions = <String>['variantId = :variantId'];
      final arguments = <String, dynamic>{'variantId': variantId};
      if (transactionId != null && transactionId.isNotEmpty) {
        conditions.add(
          '(transactionId = :transactionId OR transaction_id = :transactionId)',
        );
        arguments['transactionId'] = transactionId;
      }
      conditions.add('active = :active');
      arguments['active'] = true;

      final query =
          'SELECT * FROM transaction_items WHERE ${conditions.join(' AND ')} ORDER BY updatedAt DESC LIMIT 1';
      final result = await ditto.store.execute(query, arguments: arguments);
      if (result.items.isEmpty) return null;

      final doc = Map<String, dynamic>.from(result.items.first.value);
      // Deliberately not awaited: a decode failure must reach the caller, not
      // the catch below. Callers read null as "no such item" (addTransactionItems
      // would then add a duplicate row for an item that exists but failed to
      // decode), so only query errors may become null here.
      // ignore: unawaited_return_in_try_block
      return TransactionItemDittoAdapter.instance.fromDittoDocument(doc);
    } catch (e, s) {
      talker.error('Capella getTransactionItem: $e', s);
      return null;
    }
  }

  @override
  Future<List<TransactionItem>> transactionItems({
    String? transactionId,
    bool? doneWithTransaction,
    String? branchId,
    String? variantId,
    String? id,
    bool? active,
    bool fetchRemote = false,
    String? requestId,
    bool forceRealData = true,
    List<String>? itemIds,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized:9');
        return [];
      }

      String query = 'SELECT * FROM transaction_items';
      final arguments = <String, dynamic>{};
      final conditions = <String>[];

      if (transactionId != null) {
        conditions.add(
          '(transactionId = :transactionId OR transaction_id = :transactionId)',
        );
        arguments['transactionId'] = transactionId;
      }
      if (requestId != null) {
        conditions.add('inventoryRequestId = :requestId');
        arguments['requestId'] = requestId;
      }
      if (branchId != null) {
        conditions.add('(branchId = :branchId OR branch_id = :branchId)');
        arguments['branchId'] = branchId;
      }
      if (variantId != null) {
        conditions.add('variantId = :variantId');
        arguments['variantId'] = variantId;
      }
      if (id != null) {
        conditions.add('id = :id');
        arguments['id'] = id;
      }
      final flags = transactionItemFlagFilters(
        active: active,
        doneWithTransaction: doneWithTransaction,
        pinnedToTransaction: transactionId != null,
      );
      conditions.addAll(flags.conditions);
      arguments.addAll(flags.arguments);
      if (itemIds != null && itemIds.isNotEmpty) {
        final idParts = <String>[];
        for (var i = 0; i < itemIds.length; i++) {
          idParts.add('id = :itemId$i');
          arguments['itemId$i'] = itemIds[i];
        }
        conditions.add('(${idParts.join(' OR ')})');
      }

      if (conditions.isNotEmpty) {
        query += ' WHERE ' + conditions.join(' AND ');
      }

      // Simple one-time fetch - no subscriptions needed here
      // (subscriptions are managed globally, not per-query)
      final result = await ditto.store.execute(query, arguments: arguments);

      return result.items.map((doc) {
        final data = Map<String, dynamic>.from(doc.value);
        return _convertFromDittoDocument(data);
      }).toList();
    } catch (e) {
      talker.error('Error getting transaction items: $e');
      return [];
    }
  }

  /// Fetches transaction items for MULTIPLE transaction IDs in a single query.
  /// Use this for bulk operations (e.g. export tax calculation) to avoid N+1 queries.
  @override
  Future<Map<String, List<TransactionItem>>> transactionItemsForIds(
    List<String> transactionIds,
  ) async {
    if (transactionIds.isEmpty) return {};
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for transactionItemsForIds');
        return {};
      }

      // Dual-key OR join (parity with data-connector): snake_case has appeared on synced rows.
      final orParts = <String>[];
      final arguments = <String, dynamic>{};
      for (var i = 0; i < transactionIds.length; i++) {
        orParts.add('(transactionId = :t$i OR transaction_id = :t$i)');
        arguments['t$i'] = transactionIds[i];
      }
      final query =
          'SELECT * FROM transaction_items WHERE (${orParts.join(' OR ')})';

      final result = await ditto.store.execute(query, arguments: arguments);

      // Group by transactionId
      final grouped = <String, List<TransactionItem>>{};
      for (final doc in result.items) {
        final data = Map<String, dynamic>.from(doc.value);
        final tid = _dittoTransactionIdLink(data);
        if (tid == null) continue;
        final item = _convertFromDittoDocument(data);
        grouped.putIfAbsent(tid, () => []).add(item);
      }
      return grouped;
    } catch (e) {
      talker.error('Error in transactionItemsForIds: $e');
      return {};
    }
  }

  bool _reportItemBranchMatches(TransactionItem item, String branchId) {
    final rowBranch = item.branchId?.toString().trim();
    if (rowBranch == null || rowBranch.isEmpty) return true;
    return rowBranch == branchId;
  }

  List<TransactionItem> _parseTransactionItemQuery(dynamic queryResult) {
    final items = <TransactionItem>[];
    for (final doc in queryResult.items) {
      try {
        final data = Map<String, dynamic>.from(doc.value);
        items.add(_convertFromDittoDocument(data));
      } catch (e) {
        talker.error('Error converting transaction item row: $e');
      }
    }
    return items;
  }

  /// Ditto Playground–verified window: branchId + createdAt inclusive day.
  Future<List<TransactionItem>> _fetchTransactionItemsPlaygroundScope({
    required DateTime localStartDate,
    required DateTime localEndDate,
    required String branchId,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return [];
    final arguments = {
      'branchId': branchId,
      'startDate': localStartDate.toIso8601String(),
      'endDate': localEndDate.toIso8601String(),
    };
    // Both spellings of the branch link, same window. A non-empty result here
    // ends the report scope, so lines written with only `branch_id` used to be
    // dropped whenever any `branchId` line existed (a sale mixing the two
    // was undercounted).
    final camel = await ditto.store.execute(
      reportScopeItemsByBranchIdDql,
      arguments: arguments,
    );
    final snake = await ditto.store.execute(
      reportScopeItemsByBranchSnakeDql,
      arguments: arguments,
    );
    return mergeTransactionItemsById(
      _parseTransactionItemQuery(camel),
      _parseTransactionItemQuery(snake),
    ).where((i) => _reportItemBranchMatches(i, branchId)).toList();
  }

  /// One-shot fetch using the same DQL scope as [transactionItemsStreams] (pre–May-26 report path).
  Future<List<TransactionItem>> _fetchTransactionItemsLegacyStreamScope({
    required DateTime localStartDate,
    required DateTime endDate,
    required String branchId,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return [];
    final query =
        'SELECT * FROM transaction_items WHERE '
        '(branchId = :branchId OR branch_id = :branchId) AND '
        'createdAt >= :startDate AND createdAt <= :endDate '
        'ORDER BY createdAt DESC';
    final result = await ditto.store.execute(
      query,
      arguments: {
        'branchId': branchId,
        'startDate': localStartDate.toIso8601String(),
        // Matches [transactionItemsStreams]: end of selected day + 1 day bound.
        'endDate': endDate.add(const Duration(days: 1)).toIso8601String(),
      },
    );
    return _parseTransactionItemQuery(
      result,
    ).where((i) => _reportItemBranchMatches(i, branchId)).toList();
  }

  /// Inclusive report-day window (Ditto playground / transaction paging parity).
  Future<List<TransactionItem>> _fetchTransactionItemsInclusiveDayScope({
    required DateTime localStartDate,
    required DateTime localEndDate,
    required String branchId,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return [];
    final dateClause =
        '((createdAt >= :startDate AND createdAt <= :endDate) OR '
        '(created_at >= :startDate AND created_at <= :endDate) OR '
        '(lastTouched >= :startDate AND lastTouched <= :endDate) OR '
        '(last_touched >= :startDate AND last_touched <= :endDate))';
    final query =
        'SELECT * FROM transaction_items WHERE '
        '(branchId = :branchId OR branch_id = :branchId) AND $dateClause '
        'ORDER BY createdAt DESC';
    final result = await ditto.store.execute(
      query,
      arguments: {
        'branchId': branchId,
        'startDate': localStartDate.toIso8601String(),
        'endDate': localEndDate.toIso8601String(),
      },
    );
    return _parseTransactionItemQuery(
      result,
    ).where((i) => _reportItemBranchMatches(i, branchId)).toList();
  }

  /// All PLU rows for Transaction Reports in [startDate]…[endDate] (branch-scoped).
  /// Restores pre-regression stream loading; callers filter to sale ids as needed.
  ///
  /// A failed read returns `[]`, like an empty day, unless [rethrowErrors]:
  /// then it throws, so a caller can keep what it had and retry.
  Future<List<TransactionItem>> fetchTransactionItemsReportScope({
    required DateTime startDate,
    required DateTime endDate,
    required String branchId,
    bool rethrowErrors = false,
  }) async {
    try {
      final localStartDate = DateTime(
        startDate.year,
        startDate.month,
        startDate.day,
      );
      final localEndDate = DateTime(
        endDate.year,
        endDate.month,
        endDate.day,
        23,
        59,
        59,
        999,
      );

      var lines = await _fetchTransactionItemsPlaygroundScope(
        localStartDate: localStartDate,
        localEndDate: localEndDate,
        branchId: branchId,
      );
      if (lines.isNotEmpty) return lines;

      lines = await _fetchTransactionItemsLegacyStreamScope(
        localStartDate: localStartDate,
        endDate: endDate,
        branchId: branchId,
      );
      if (lines.isNotEmpty) return lines;

      lines = await _fetchTransactionItemsInclusiveDayScope(
        localStartDate: localStartDate,
        localEndDate: localEndDate,
        branchId: branchId,
      );
      if (lines.isNotEmpty) return lines;

      // Last resort: bulk link by parent sale id (export / legacy payloads).
      return [];
    } catch (e, s) {
      talker.error('fetchTransactionItemsReportScope: $e', s);
      if (rethrowErrors) rethrow;
      return [];
    }
  }

  /// @deprecated Prefer [fetchTransactionItemsReportScope].
  Future<List<TransactionItem>> transactionItemsInReportDateRange({
    required DateTime startDate,
    required DateTime endDate,
    required String branchId,
  }) => fetchTransactionItemsReportScope(
    startDate: startDate,
    endDate: endDate,
    branchId: branchId,
  );

  num? _dittoOptNum(dynamic v) {
    if (v == null) return null;
    if (v is num) return v;
    return num.tryParse(v.toString());
  }

  String? _dittoOptString(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  String? _dittoFirstString(Map<String, dynamic> data, List<String> keys) {
    for (final k in keys) {
      final s = _dittoOptString(data[k]);
      if (s != null) return s;
    }
    return null;
  }

  /// Parses line items embedded in a delegation payload (no branch filter).
  List<TransactionItem> transactionItemsFromDelegationSnapshots(
    List<dynamic> rawSnapshots,
  ) {
    final items = <TransactionItem>[];
    for (final entry in rawSnapshots) {
      if (entry is! Map) continue;
      items.add(_convertFromDittoDocument(Map<String, dynamic>.from(entry)));
    }
    return items;
  }

  /// Convert Ditto document to TransactionItem model
  TransactionItem _convertFromDittoDocument(Map<String, dynamic> data) {
    DateTime? lastTouched;
    if (data['lastTouched'] != null) {
      if (data['lastTouched'] is String) {
        lastTouched = DateTime.parse(data['lastTouched']);
      } else {
        lastTouched = data['lastTouched'];
      }
    }

    return TransactionItem(
      id: _dittoDocumentId(data),
      name: data['name'] ?? '',
      transactionId: _dittoTransactionIdLink(data),
      variantId: data['variantId'],
      qty: _dittoOptNum(data['qty']) ?? 0,
      price: _dittoOptNum(data['price']) ?? 0,
      discount: _dittoOptNum(data['discount']) ?? 0,
      taxAmt: _dittoOptNum(data['taxAmt']),
      remainingStock: _dittoOptNum(data['remainingStock']),
      active: data['active'] ?? true,
      doneWithTransaction: data['doneWithTransaction'] ?? false,
      lastTouched: lastTouched,
      branchId: _dittoFirstString(data, ['branchId', 'branch_id']),
      taxTyCd: data['taxTyCd'],
      bcd: _dittoFirstString(data, ['bcd', 'barcode', 'Barcode', 'barCode']),
      sku: _dittoOptString(data['sku']),
      itemClsCd: data['itemClsCd'],
      itemTyCd: data['itemTyCd'],
      itemStdNm: data['itemStdNm'],
      orgnNatCd: data['orgnNatCd'],
      pkgUnitCd: data['pkgUnitCd'],
      qtyUnitCd: data['qtyUnitCd'],
      totAmt: _dittoOptNum(data['totAmt']),
      prc: _dittoOptNum(data['prc']) ?? 0,
      splyAmt: _dittoOptNum(data['splyAmt']),
      tin: data['tin'],
      bhfId: data['bhfId'],
      dftPrc: _dittoOptNum(data['dftPrc']) ?? 0,
      addInfo: data['addInfo'],
      isrccCd: data['isrccCd'],
      isrccNm: data['isrccNm'],
      isrcRt: _dittoOptNum(data['isrcRt'])?.toInt() ?? 0,
      isrcAmt: _dittoOptNum(data['isrcAmt'])?.toInt() ?? 0,
      taxblAmt: _dittoOptNum(data['taxblAmt']),
      dcRt: _dittoOptNum(data['dcRt']) ?? 0,
      dcAmt: _dittoOptNum(data['dcAmt']) ?? 0,
      isrcAplcbYn: data['isrccAplcbYn'],
      useYn: data['useYn'],
      regrId: data['regrId'],
      regrNm: data['regrNm'],
      modrId: data['modrId'],
      modrNm: data['modrNm'],
      itemSeq: data['itemSeq'],
      itemCd: data['itemCd'],
      itemNm: data['itemNm'],
      pkg: data['pkg'],
      ebmSynced: data['ebmSynced'],
      isRefunded: data['isRefunded'],
      ttCatCd: data['ttCatCd'],
      taxPercentage: _dittoOptNum(data['taxPercentage']),
      supplyPriceAtSale: _dittoOptNum(data['supplyPriceAtSale']),
      // Stock-request approval fields (Approve All / Incoming Orders).
      quantityRequested: _dittoOptNum(data['quantityRequested'])?.toInt(),
      quantityApproved: _dittoOptNum(data['quantityApproved'])?.toInt(),
      quantityShipped: _dittoOptNum(data['quantityShipped'])?.toInt(),
      inventoryRequestId: _dittoFirstString(data, [
        'inventoryRequestId',
        'inventory_request_id',
      ]),
      ignoreForReport: data['ignoreForReport'] == true,
      createdAt: data['createdAt'] != null
          ? DateTime.tryParse(data['createdAt'].toString())
          : null,
      updatedAt: data['updatedAt'] != null
          ? DateTime.tryParse(data['updatedAt'].toString())
          : null,
    );
  }

  /// Compact log line for a cart snapshot: totals plus the duplicate-variant
  /// signal, without dumping every id.
  String _summarizeItems(List<TransactionItem> items) {
    if (items.isEmpty) return '0 rows';
    final qtyByVariant = <String, num>{};
    num totalQty = 0;
    for (final item in items) {
      final key = item.variantId ?? '?';
      qtyByVariant[key] = (qtyByVariant[key] ?? 0) + item.qty;
      totalQty += item.qty;
    }
    final dupRows = items.length - qtyByVariant.length;
    final sample = qtyByVariant.entries
        .take(3)
        .map((e) => '${_shortId(e.key)}x${e.value}')
        .join(' ');
    final more = qtyByVariant.length > 3 ? ' +${qtyByVariant.length - 3}' : '';
    return '${items.length} rows, ${qtyByVariant.length} variants, qty $totalQty'
        '${dupRows > 0 ? ', $dupRows dup row(s)' : ''} [$sample$more]';
  }

  String _shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

  @override
  Stream<List<TransactionItem>> transactionItemsStreams({
    String? transactionId,
    String? branchId,
    DateTime? startDate,
    String? branchIdString,
    DateTime? endDate,
    bool? doneWithTransaction,
    bool? active,
    String? requestId,
    bool fetchRemote = false,
    bool forceRealData = true,
  }) {
    final ditto = dittoHandle;
    if (ditto == null) {
      talker.error('Ditto not initialized:10');
      return Stream.value([]);
    }

    const baseQuery = 'SELECT * FROM transaction_items';
    final arguments = <String, dynamic>{};
    final conditions = <String>[];

    if (transactionId != null) {
      conditions.add(
        '(transactionId = :transactionId OR transaction_id = :transactionId)',
      );
      arguments['transactionId'] = transactionId;
    }
    if (branchId != null) {
      conditions.add('(branchId = :branchId OR branch_id = :branchId)');
      arguments['branchId'] = branchId;
    }
    final flags = transactionItemFlagFilters(
      active: active,
      doneWithTransaction: doneWithTransaction,
      pinnedToTransaction: transactionId != null,
    );
    // Flags sit where they always did in the WHERE clause; they are spliced
    // in below so a pinned ticket's subscription can leave them out.
    final flagsAt = conditions.length;
    arguments.addAll(flags.arguments);
    if (requestId != null) {
      conditions.add('inventoryRequestId = :requestId');
      arguments['requestId'] = requestId;
    }

    // Handle date filtering
    if (startDate != null || endDate != null) {
      if (startDate != null && endDate != null) {
        conditions.add('createdAt >= :startDate');
        conditions.add('createdAt <= :endDate');
        arguments['startDate'] = startDate.toIso8601String();
        arguments['endDate'] = endDate
            .add(const Duration(days: 1))
            .toIso8601String();
      } else if (startDate != null) {
        conditions.add('createdAt >= :startDate');
        arguments['startDate'] = startDate.toIso8601String();
      } else if (endDate != null) {
        conditions.add('createdAt <= :endDate');
        arguments['endDate'] = endDate
            .add(const Duration(days: 1))
            .toIso8601String();
      }
    }

    String withWhere(List<String> where) =>
        where.isEmpty ? baseQuery : '$baseQuery WHERE ${where.join(' AND ')}';
    final queryConditions = [...conditions]
      ..insertAll(flagsAt, flags.conditions);
    // A ticket's subscription replicates all of its lines: the flag filters
    // only shape what is shown, and a superset of one ticket costs nothing.
    final subscriptionConditions = transactionId != null
        ? conditions
        : queryConditions;
    // Ditto 5: sync subscriptions reject ORDER BY; use unordered query for replication only.
    final subscriptionQuery = withWhere(subscriptionConditions);
    final query = '${withWhere(queryConditions)} ORDER BY createdAt DESC';

    /// A workaround to first register to whole data instead of subset
    /// this is because after test on new device, it can't pull data using complex query
    /// there is open issue on ditto https://support.ditto.live/hc/en-us/requests/2648?page=1
    ///
    /// NOTE: Broad subscription DISABLED - causes duplicate query warnings
    /// The specific subscription below is sufficient for most cases

    // The sync subscription and the observer below are blocking FFI calls on
    // the UI isolate; both are registered after the first paint (see
    // [afterFirstPaint]), behind a seeded stream.
    SyncSubscriptionLease? subscription;
    final controller = StreamController<List<TransactionItem>>.broadcast();
    dynamic observer;
    var cancelled = false;

    // Set once the observer has delivered to this stream. A read still in
    // flight then holds rows no newer than the observer's, so it is dropped.
    var observed = false;

    // Set once rows reached this stream, or once it was told setup failed:
    // a failed step then adds nothing more.
    var answered = false;

    // Setup ended with nothing delivered: one error, so the cart shows it
    // instead of loading forever (as a registration that threw used to).
    void fail(Object e, StackTrace s) {
      if (cancelled || controller.isClosed || answered) return;
      answered = true;
      controller.addError(e, s);
    }

    List<TransactionItem> convertItems(dynamic result, String label) {
      final items = <TransactionItem>[];
      for (final doc in result.items) {
        try {
          final data = Map<String, dynamic>.from(doc.value);
          items.add(_convertFromDittoDocument(data));
        } catch (e) {
          talker.error('Error converting transaction item ($label): $e');
        }
      }
      talker.debug(
        'transactionItemsStreams $label txn=${transactionId ?? '-'}: '
        '${_summarizeItems(items)}',
      );
      return items;
    }

    // The observer only fires on *changes*, and a joined one sends no initial
    // result, so the stream is seeded (and reconciled after registering) by an
    // async read of the same query.
    Future<void> emitSnapshot(String label, {bool last = false}) async {
      try {
        final result = await ditto.store.execute(query, arguments: arguments);
        if (cancelled || controller.isClosed || observed) return;
        answered = true;
        controller.add(convertItems(result, label));
      } catch (e, s) {
        talker.error('Error reading transaction items stream ($label): $e');
        if (last) fail(e, s);
      }
    }

    // Shared: the cart's lines are watched again on every rebuild of the
    // cart providers, and registering is a synchronous FFI call that blocks
    // the UI while Ditto is busy. A rebuild rejoins the registered observer.
    bool registerObserver() {
      final live = sharedStoreObservers.register(
        ditto: ditto,
        name: 'transactionItems',
        collection: 'transaction_items',
        query: query,
        arguments: arguments,
        onChange: (dynamic queryResult) {
          if (cancelled || controller.isClosed) return;
          observed = true;
          answered = true;
          final items = convertItems(queryResult, 'onChange');
          // Ditto has just told us what this cart holds. Adopting it keeps the
          // add path's cache honest whatever changed the rows — a delete, a qty
          // edit, bar mode, or another device — instead of relying on every
          // mutation site remembering to invalidate.
          //
          // This query is filtered (active / doneWithTransaction / branchId), so
          // what it reports is not always the whole cart, and [seed] replaces the
          // entry wholesale. The add path therefore treats a cache *miss* as
          // unproven and confirms it against the store before inserting — see
          // saveTransactionItem — so an omitted row can no longer become a
          // duplicate line for the same variant.
          if (transactionId != null && transactionId.isNotEmpty) {
            cartLineDocCache.seed(
              transactionId: transactionId,
              rows: [
                for (final doc in queryResult.items)
                  Map<String, dynamic>.from(doc.value),
              ],
            );
          }
          controller.add(items);
        },
      );
      observer = live;
      return live.joined;
    }

    // Replication from other devices, shared by every stream of this cart
    // so a rebuild neither registers nor cancels it. Unordered: Ditto 5
    // rejects ORDER BY on sync subscriptions. A failure only loses sync:
    // the local observer still keeps the cart honest about this till's writes.
    void subscribe() {
      talker.debug('Registering specific subscription: $subscriptionQuery');
      final preparedTi = prepareDqlSyncSubscription(
        subscriptionQuery,
        arguments,
      );
      try {
        subscription = sharedSyncSubscriptionLeases.acquire(
          ditto,
          preparedTi.dql,
          arguments: preparedTi.arguments,
        );
      } catch (e) {
        talker.error('Error registering transaction items subscription: $e');
      }
    }

    // Rows first; live updates and sync once the screen has painted them. A
    // failed seed still goes on to register, so later writes reach the cart.
    unawaited(() async {
      await emitSnapshot('seed');
      await afterFirstPaint();
      if (cancelled || controller.isClosed) return;
      var joined = false;
      try {
        joined = registerObserver();
      } catch (e, s) {
        talker.error('Error registering transaction items observer: $e');
        fail(e, s);
      }
      subscribe();
      // A new observer gets Ditto's current result. A joined one sends
      // nothing until the next change, so a change between the seed and now
      // (a qty edit during the wait) is read here, dropped if the observer
      // delivers first.
      if (joined) await emitSnapshot('reconcile', last: true);
    }());

    controller.onCancel = () async {
      cancelled = true;
      talker.debug('Cleaning up transactionItemsStreams subscriptions');
      await cancelDittoStoreObserver(observer);
      subscription?.release();
      if (!controller.isClosed) {
        await controller.close();
      }
      talker.debug('Cleanup completed for transactionItemsStreams');
    };

    return controller.stream;
  }

  Future<void> updateTransactionItem({
    double? qty,
    required String transactionItemId,
    double? discount,
    bool? active,
    double? taxAmt,
    int? quantityApproved,
    int? quantityRequested,
    bool? ebmSynced,
    bool? isRefunded,
    bool? incrementQty,
    double? price,
    double? prc,
    bool? doneWithTransaction,
    int? quantityShipped,
    double? taxblAmt,
    double? totAmt,
    double? dcRt,
    double? dcAmt,
    required bool ignoreForReport,
    bool skipParentSaleSubtotalRecalc = false,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized:12');
        return;
      }

      final updates = <String, dynamic>{};
      if (qty != null)
        updates['qty'] = incrementQty == true ? 'qty + $qty' : qty;
      if (discount != null) updates['discount'] = discount;
      if (active != null) updates['active'] = active;
      if (taxAmt != null) updates['taxAmt'] = taxAmt;
      if (ebmSynced != null) updates['ebmSynced'] = ebmSynced;
      if (isRefunded != null) updates['isRefunded'] = isRefunded;
      if (price != null) updates['price'] = price;
      if (prc != null) updates['prc'] = prc;
      if (doneWithTransaction != null)
        updates['doneWithTransaction'] = doneWithTransaction;
      if (taxblAmt != null) updates['taxblAmt'] = taxblAmt;
      if (totAmt != null) updates['totAmt'] = totAmt;
      if (dcRt != null) updates['dcRt'] = dcRt;
      if (dcAmt != null) updates['dcAmt'] = dcAmt;

      if (updates.isEmpty) return;

      final setClause = updates.keys
          .map(
            (key) => key == 'qty' && incrementQty == true
                ? '$key = $key + :qty'
                : '$key = :$key',
          )
          .join(', ');

      // The add path caches this cart's lines by variant; a row changed here
      // (qty stepper, discount, refund flag) must not stay cached as it was.
      cartLineDocCache.forgetAll();
      final query =
          'UPDATE transaction_items SET $setClause WHERE _id = :id OR id = :id';
      final arguments = Map<String, dynamic>.from(updates);
      arguments['id'] = transactionItemId;
      if (incrementQty == true && qty != null) {
        arguments['qty'] = qty;
      }

      await ditto.store.execute(query, arguments: arguments);
    } catch (e) {
      talker.error('Error updating transaction item: $e');
    }
  }
}

/// Report scope, first tier: lines linked by `branchId` in the window
/// (Ditto Playground–verified).
const String reportScopeItemsByBranchIdDql =
    'SELECT * FROM transaction_items WHERE branchId = :branchId AND '
    'createdAt >= :startDate AND createdAt <= :endDate '
    'ORDER BY createdAt DESC';

/// The same window for lines linked only by the snake_case `branch_id`.
const String reportScopeItemsByBranchSnakeDql =
    'SELECT * FROM transaction_items WHERE branch_id = :branchId AND '
    'createdAt >= :startDate AND createdAt <= :endDate '
    'ORDER BY createdAt DESC';

/// [first] then the lines of [second] not already in it, by id. A line
/// carrying both branch spellings comes back from both queries once.
List<TransactionItem> mergeTransactionItemsById(
  List<TransactionItem> first,
  List<TransactionItem> second,
) {
  final seen = {for (final item in first) item.id};
  return [
    ...first,
    for (final item in second)
      if (seen.add(item.id)) item,
  ];
}
