import 'dart:async';

import 'package:ditto_live/ditto_live.dart' show SyncSubscription, QueryResult;
import 'package:flipper_models/ebm_helper.dart';
import 'package:flipper_models/helper_models.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/keyed_sync_subscriptions.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/utils/stock_ditto_doc.dart';
import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:flipper_models/sync/utils/inventory_request_doc.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_models/sync/utils/stock_request_id.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:uuid/uuid.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:synchronized/synchronized.dart';
import 'package:talker/talker.dart';
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// How often the batched stock watcher ([CapellaStockMixin.watchStocksByIds])
/// may emit during a burst of changes; the first change always emits at once.
const Duration stockWatchCoalesceWindow = Duration(milliseconds: 300);

mixin CapellaStockMixin implements StockInterface {
  Repository get repository;
  Talker get talker;
  DittoService get dittoService => DittoService.instance;

  /// The Ditto instance the stock watchers use. [dittoService] is typed to the
  /// real `Ditto`, which a unit test cannot build, so tests override this with
  /// an in-memory store.
  dynamic get dittoHandle => dittoService.dittoInstance;

  @override
  Future<String> createStockRequest(
    List<TransactionItem> items, {
    required String mainBranchId,
    required String subBranchId,
    String? deliveryNote,
    String? orderNote,
    String? financingId,
    String? requestId,
    String? mainBranchName,
    String? subBranchName,
  }) async {
    try {
      final String id = stockRequestId(requestId);
      final ditto = dittoHandle;
      if (ditto == null) {
        throw Exception('Ditto not initialized:004');
      }
      // A caller that may send the same request twice (a retry after a
      // failure) passes its own id. If an earlier try landed (perhaps only
      // partly, or before the requester edited the draft), the retry stores
      // what they see now and relinks the lines, while the supplier has not
      // touched it. Once they have, it is kept as it stands: rewriting it
      // would reset their progress (status, approved and shipped quantities).
      final sent = requestId == null
          ? null
          : (await requests(requestId: requestId)).firstOrNull;
      if (sent != null) {
        if (!stockRequestUntouched(sent)) {
          talker.info('Stock request $id already being handled; kept as is');
          return id;
        }
        await ditto.store.execute(
          'UPDATE stock_requests SET transactionItems = :lines, '
          'itemCounts = :itemCounts, deliveryNote = :deliveryNote, '
          'orderNote = :orderNote, updatedAt = :updatedAt '
          "WHERE _id = :id AND status = '${RequestStatus.pending}'",
          arguments: {
            'lines': stockRequestLineDocs(items, id),
            'itemCounts': items.length,
            'deliveryNote': deliveryNote,
            'orderNote': orderNote,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
            'id': id,
          },
        );
        await _linkRequestLines(ditto, items, id);
        return id;
      }
      final String? bhfId = await ProxyService.box.bhfId();
      // The other side cannot look these up: a supplier in another business
      // is never synced to the requester's device and the reverse. They ride
      // on the request so both screens can name the branches. Best effort and
      // local only: Send never waits on the network for a name, a missing
      // one is left out and readers fall back to a lookup.
      final String? mainName =
          mainBranchName ?? await localBranchName(ditto, mainBranchId);
      final String? subName =
          subBranchName ?? await localBranchName(ditto, subBranchId);
      int? tin = await effectiveTin(branchId: ProxyService.box.getBranchId()!);

      FinanceProvider? provider;
      if (financingId != null) {
        provider = (await repository.get<FinanceProvider>(
          policy: OfflineFirstGetPolicy.awaitRemoteWhenNoneExist,
          query: Query(where: [Where('id').isExactly(financingId)]),
        )).firstOrNull;
      }

      final financing = Financing(
        id: provider?.id,
        provider: provider,
        requested: true,
        amount: items.fold(
          0,
          (previousValue, element) => previousValue! + element.price,
        ),
        status: 'pending',
        financeProviderId: provider?.id,
        approvalDate: DateTime.now().toUtc(),
      );

      // await repository.upsert(financing);

      final InventoryRequest request = InventoryRequest(
        id: id,
        mainBranchId: mainBranchId,
        subBranchId: subBranchId,
        financing: financing,
        createdAt: DateTime.now().toUtc(),
        status: RequestStatus.pending,
        deliveryNote: deliveryNote,
        orderNote: orderNote,
        bhfId: bhfId,
        tinNumber: tin!.toString(),
        branchId: (await ProxyService.strategy.activeBranch(
          branchId: ProxyService.box.getBranchId()!,
        )).id,
        financingId: financingId,
        itemCounts: items.length,
        transactionItems: items
            .map((item) => item.copyWith(inventoryRequestId: id))
            .toList(),
      );

      final requestDoc = {
        '_id': request.id,
        'mainBranchId': request.mainBranchId,
        'subBranchId': request.subBranchId,
        if (mainName != null && mainName.isNotEmpty) 'mainBranchName': mainName,
        if (subName != null && subName.isNotEmpty) 'subBranchName': subName,
        'branchId': request.branchId,
        'createdAt': request.createdAt?.toIso8601String(),
        'status': request.status,
        'deliveryDate': request.deliveryDate?.toIso8601String(),
        'deliveryNote': request.deliveryNote,
        'orderNote': request.orderNote,
        'customerReceivedOrder': request.customerReceivedOrder,
        'driverRequestDeliveryConfirmation':
            request.driverRequestDeliveryConfirmation,
        'driverId': request.driverId,
        'updatedAt': request.updatedAt?.toIso8601String(),
        'itemCounts': request.itemCounts,
        'bhfId': request.bhfId,
        'tinNumber': request.tinNumber,
        'financingId': request.financingId,
        'transactionItems': stockRequestLineDocs(items, id),
      };

      await ditto.store.execute(
        '''
  INSERT INTO stock_requests
  DOCUMENTS (:request)
  ON ID CONFLICT DO UPDATE
  ''',
        arguments: {'request': requestDoc},
      );

      await _linkRequestLines(ditto, items, id);

      return id;
    } catch (e) {
      talker.error('Error in createStockRequest: $e');
      rethrow;
    }
  }

  /// Links the request's lines to it and stores the approval quantities
  /// Approve All reads.
  Future<void> _linkRequestLines(
    dynamic ditto,
    List<TransactionItem> items,
    String id,
  ) async {
    for (var item in items) {
      final qtyRequested =
          item.quantityRequested ?? item.qty.round().clamp(1, 1 << 30);
      await ditto.store.execute(
        'UPDATE transaction_items SET '
        'inventoryRequestId = :requestId, '
        'quantityRequested = :quantityRequested, '
        'quantityApproved = :quantityApproved '
        'WHERE _id = :id OR id = :id',
        arguments: {
          'requestId': id,
          'quantityRequested': qtyRequested,
          'quantityApproved': item.quantityApproved ?? 0,
          'id': item.id,
        },
      );
    }
  }

  @override
  Future<Stock?> getStockById({required String id}) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized:3');
        throw Exception('Ditto not initialized:4');
      }
      var result = await ditto.store.execute(
        stockSelectWithMilliDql(whereClause: '_id = :id OR id = :id LIMIT 1'),
        arguments: {'id': id},
      );

      if (result.items.isEmpty) return null;

      final stockData = Map<String, dynamic>.from(result.items.first.value);
      return stockFromDittoDocument(stockData);
    } catch (e) {
      talker.error('Error getting stock by ID: $e');
      return null;
    }
  }

  @override
  Future<Map<String, Stock>> batchGetStocksByIds(List<String> ids) async {
    final unique = ids
        .where((id) => id.trim().isNotEmpty)
        .map((id) => id.trim())
        .toSet()
        .toList();
    if (unique.isEmpty) return {};

    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized batchGetStocksByIds');
      return {};
    }

    try {
      final placeholders = unique
          .asMap()
          .entries
          .map((e) => ':s${e.key}')
          .join(', ');
      final arguments = <String, dynamic>{
        for (var i = 0; i < unique.length; i++) 's$i': unique[i],
      };
      final query = stockSelectWithMilliDql(
        whereClause: '_id IN ($placeholders) OR id IN ($placeholders)',
      );
      final result = await ditto.store.execute(query, arguments: arguments);

      final out = <String, Stock>{};
      for (final doc in result.items) {
        final data = Map<String, dynamic>.from(doc.value);
        final stock = stockFromDittoDocument(data);
        _indexStockByIdKeys(out, stock, data);
      }
      return out;
    } catch (e, st) {
      talker.warning(
        'batchGetStocksByIds failed ($e), falling back per id\n$st',
      );
      final out = <String, Stock>{};
      for (final id in unique) {
        try {
          final stock = await getStockById(id: id);
          if (stock != null) out[id] = stock;
        } catch (_) {}
      }
      return out;
    }
  }

  /// Watch stock by ID and get updates as a stream
  Stream<Stock?> watchStockById(String id) {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized:5');
        return Stream.value(null);
      }

      final controller = StreamController<Stock?>.broadcast();
      dynamic observer;

      // Initialize async to register subscription first
      () async {
        try {
          final query = stockSelectWithMilliDql(whereClause: '_id = :id');
          final arguments = {'id': id};

          // Subscribe to ensure we have the latest data from Ditto mesh
          final prepared = prepareDqlSyncSubscription(query, arguments);
          SharedSyncSubscriptions.register(
            ditto,
            prepared.dql,
            arguments: prepared.arguments,
          );

          // Use registerObserver with initial data fetch
          final completer = Completer<Stock?>();
          observer = registerTrackedObserver(
            ditto: ditto,
            name: 'stockById',
            collection: 'stocks',
            query: query,
            arguments: arguments,
            onChange: (QueryResult queryResult) {
              if (controller.isClosed) return;

              if (queryResult.items.isNotEmpty) {
                final stockData = Map<String, dynamic>.from(
                  queryResult.items.first.value,
                );
                final stock = stockFromDittoDocument(stockData);

                // Complete on first data if not yet completed
                if (!completer.isCompleted) {
                  completer.complete(stock);
                }

                controller.add(stock);
              } else {
                if (!completer.isCompleted) {
                  completer.complete(null);
                }
                controller.add(null);
              }
            },
          );

          // Wait for initial data or timeout
          await completer.future.timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              if (!completer.isCompleted) {
                talker.warning('Timeout waiting for stock: $id');
                completer.complete(null);
              }
              return null;
            },
          );
        } catch (e) {
          talker.error('Error setting up stock observer: $e');
          controller.add(null);
        }
      }();

      controller.onCancel = () async {
        await observer?.cancel();
        await controller.close();
      };

      return controller.stream;
    } catch (e) {
      talker.error('Error watching stock by ID: $e');
      return Stream.value(null);
    }
  }

  /// Convert Ditto document to Stock model
  void _indexStockByIdKeys(
    Map<String, Stock> out,
    Stock stock,
    Map<String, dynamic> data,
  ) {
    out[stock.id] = stock;
    final logicalId = data['id']?.toString();
    if (logicalId != null && logicalId.isNotEmpty) {
      out[logicalId] = stock;
    }
    final dittoId = data['_id']?.toString();
    if (dittoId != null && dittoId.isNotEmpty) {
      out[dittoId] = stock;
    }
  }

  Future<Map<String, dynamic>?> _selectStockRaw(String stockId) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return null;
    final result = await ditto.store.execute(
      stockSelectWithMilliDql(
        whereClause: '_id = :stockId OR id = :stockId LIMIT 1',
      ),
      arguments: {'stockId': stockId},
    );
    if (result.items.isEmpty) return null;
    return Map<String, dynamic>.from(result.items.first.value);
  }

  /// Seed or reconcile [currentStockMilli] from register (coexistence with old tills).
  /// Returns on-hand milli after prep (equals [toMilli] of register).
  Future<int> _ensureAndReconcileStockMilli({
    required String stockId,
    required Map<String, dynamic> data,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized: stock milli');
    }
    final registerQty = parseLooseDouble(data['currentStock']) ?? 0.0;
    final milli = parseStockMilli(data[stockCurrentStockMilliField]);
    final stamp = parseStockMilli(data[stockQtyStampField]);
    final action = stockMilliPrepAction(
      milli: milli,
      registerQty: registerQty,
      registerStampMilli: stamp,
    );
    final targetMilli = stockMilliAfterPrep(
      milli: milli,
      registerQty: registerQty,
      registerStampMilli: stamp,
    );
    // `none` and `counterWins` write nothing: the COUNTER is already the truth
    // and the register is refreshed from it by the operation that follows.
    if (action == StockMilliPrepAction.seed ||
        action == StockMilliPrepAction.reconcileFromRegister) {
      await ditto.store.execute(
        stockRestartMilliDql(),
        arguments: {'stockId': stockId, 'milli': targetMilli},
      );
      data[stockCurrentStockMilliField] = targetMilli;
    }
    return targetMilli;
  }

  Future<void> _restartStockMilli({
    required String stockId,
    required int milli,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized: restart milli');
    }
    await ditto.store.execute(
      stockRestartMilliDql(),
      arguments: {'stockId': stockId, 'milli': milli},
    );
  }

  Future<void> _incrementStockMilli({
    required String stockId,
    required int deltaMilli,
  }) async {
    if (deltaMilli == 0) return;
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized: increment milli');
    }
    await ditto.store.execute(
      stockIncrementMilliDql(),
      arguments: {'stockId': stockId, 'delta': deltaMilli},
    );
  }

  Future<void> _dualWriteRegistersFromMilli({
    required String stockId,
    required int milli,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized: dual-write registers');
    }
    await ditto.store.execute(
      stockDualWriteRegistersDql(),
      arguments: {'stockId': stockId, ...stockRegisterWriteArgs(milli)},
    );
  }

  /// Absolute qty write: COUNTER RESTART + register dual-write (and optional metadata SET).
  Future<void> _setStockQtyViaMilli({
    required String stockId,
    required double currentStock,
    required double rsdQty,
    Map<String, dynamic>? extraRegisterFields,
  }) async {
    final milli = toMilli(currentStock);
    final qty = fromMilli(milli);
    // When rsd matches current (typical), keep them equal after milli rounding.
    final rsdOut = (rsdQty - currentStock).abs() < 1e-9
        ? qty
        : fromMilli(toMilli(rsdQty));
    await _restartStockMilli(stockId: stockId, milli: milli);
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized: set stock qty');
    }
    final updateData = <String, dynamic>{
      'currentStock': qty,
      'rsdQty': rsdOut,
      stockQtyStampField: milli,
      ...?extraRegisterFields,
    };
    await ditto.store.execute(
      'UPDATE stocks SET ${updateData.keys.map((key) => '$key = :$key').join(', ')} WHERE _id = :stockId OR id = :stockId',
      arguments: {...updateData, 'stockId': stockId},
    );
  }

  /// Recreates a stock document that is missing from Ditto so an edit does not
  /// lose the quantity the operator typed.
  ///
  /// Stock rows born on the Brick side never reach Ditto (`repository.upsert`
  /// skips Ditto for Stock so a stale Brick row cannot clobber live qty), so a
  /// variant can legitimately hold a `stockId` with no document behind it. Only
  /// ids a Variant still references are healed — anything else stays an error
  /// rather than becoming orphan stock. Created zeroed: the caller's own update
  /// is applied immediately after, so nothing is double-counted.
  Future<Map<String, dynamic>?> _healMissingStockDocument(
    String stockId,
  ) async {
    Variant? variant;
    try {
      variant = await ProxyService.getStrategy(
        Strategy.capella,
      ).getVariant(stockId: stockId);
    } catch (e, st) {
      talker.warning(
        'updateStock heal: variant lookup failed for $stockId: $e\n$st',
      );
    }
    if (variant == null) return null;

    final branchId = variant.branchId.trim().isNotEmpty
        ? variant.branchId
        : (ProxyService.box.getBranchId() ?? '');
    if (branchId.trim().isEmpty) return null;

    try {
      await saveStock(
        id: stockId,
        variant: variant,
        productId: variant.productId ?? '',
        variantId: variant.id,
        branchId: branchId,
        currentStock: 0,
        rsdQty: 0,
        value: 0,
      );
      talker.warning(
        'updateStock: recreated missing stock document $stockId for variant ${variant.id}',
      );
      return await _selectStockRaw(stockId);
    } catch (e, st) {
      talker.error(
        'updateStock heal: failed to recreate stock $stockId: $e\n$st',
      );
      return null;
    }
  }

  @override
  Future<void> updateStock({
    required String stockId,
    double? qty,
    double? rsdQty,
    double? initialStock,
    bool? ebmSynced,
    double? currentStock,
    double? value,
    bool appending = false,
    DateTime? lastTouched,
    double? observedQty,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized:6');
        throw StateError('Ditto not initialized: updateStock');
      }

      final existingRow = await _selectStockRaw(stockId);
      final existingData =
          existingRow ?? await _healMissingStockDocument(stockId);
      if (existingData == null) {
        talker.error('Stock with ID $stockId not found');
        throw StateError('Stock with ID $stockId not found');
      }

      // An operator-set quantity is a movement, not an overwrite (see
      // [operatorSetDeltaMilli]): sales that synced after the operator looked
      // must survive, so everything below takes the atomic INCREMENT path.
      // Only for a row that already existed: a row healed just now has no
      // history to preserve, and a delta onto it would double-apply.
      if (observedQty != null &&
          currentStock != null &&
          !appending &&
          existingRow != null) {
        currentStock = fromMilli(
          operatorSetDeltaMilli(
            observedQty: observedQty,
            targetQty: currentStock,
          ),
        );
        rsdQty = null;
        appending = true;
      }

      final meta = <String, dynamic>{};
      if (initialStock != null) {
        final existingInitial =
            (existingData['initialStock'] as num?)?.toDouble() ?? 0;
        meta['initialStock'] = appending
            ? existingInitial + initialStock
            : initialStock;
      }
      if (value != null) {
        meta['value'] = value;
      }
      if (ebmSynced != null) {
        meta['ebmSynced'] = ebmSynced;
      }
      if (lastTouched != null) {
        meta['lastTouched'] = lastTouched.toIso8601String();
      }

      final touchesQty = currentStock != null || rsdQty != null;
      if (!touchesQty) {
        if (meta.isEmpty) return;
        await ditto.store.execute(
          'UPDATE stocks SET ${meta.keys.map((key) => '$key = :$key').join(', ')} WHERE _id = :stockId OR id = :stockId',
          arguments: {...meta, 'stockId': stockId},
        );
        return;
      }

      if (appending && currentStock != null) {
        // Refunds / production: atomic milli INCREMENT after coexistence prep.
        final available = await _ensureAndReconcileStockMilli(
          stockId: stockId,
          data: existingData,
        );
        final deltaMilli = toMilli(currentStock);
        var nextMilli = available + deltaMilli;
        if (nextMilli < 0) nextMilli = 0;
        final appliedDelta = nextMilli - available;
        if (appliedDelta != 0) {
          await _incrementStockMilli(
            stockId: stockId,
            deltaMilli: appliedDelta,
          );
        }
        final qty = fromMilli(nextMilli);
        final updateData = <String, dynamic>{
          'currentStock': qty,
          'rsdQty': qty,
          stockQtyStampField: nextMilli,
          ...meta,
        };
        await ditto.store.execute(
          'UPDATE stocks SET ${updateData.keys.map((key) => '$key = :$key').join(', ')} WHERE _id = :stockId OR id = :stockId',
          arguments: {...updateData, 'stockId': stockId},
        );
        return;
      }

      // Absolute SET (default): RESTART milli + dual-write registers.
      final registerQty = parseLooseDouble(existingData['currentStock']) ?? 0.0;
      final registerRsd =
          parseLooseDouble(existingData['rsdQty']) ?? registerQty;
      final nextCurrent = currentStock ?? registerQty;
      final nextRsd = rsdQty ?? (currentStock ?? registerRsd);
      await _ensureAndReconcileStockMilli(stockId: stockId, data: existingData);
      await _setStockQtyViaMilli(
        stockId: stockId,
        currentStock: nextCurrent,
        rsdQty: nextRsd,
        extraRegisterFields: meta.isEmpty ? null : meta,
      );
    } catch (e) {
      talker.error('Error updating stock: $e');
      rethrow;
    }
  }

  static const int _batchUpdateStocksConcurrency = 8;

  @override
  Future<void> batchUpdateStocks(
    Map<String, ({double currentStock, double rsdQty})> byStockId,
  ) async {
    if (byStockId.isEmpty) return;

    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized: batchUpdateStocks');
      throw StateError('Ditto not initialized: batchUpdateStocks');
    }

    Future<void> updateOne(String stockId, double current, double rsd) async {
      final data = await _selectStockRaw(stockId);
      if (data != null) {
        await _ensureAndReconcileStockMilli(stockId: stockId, data: data);
      }
      await _setStockQtyViaMilli(
        stockId: stockId,
        currentStock: current,
        rsdQty: rsd,
      );
    }

    final entries = byStockId.entries.toList();
    for (var i = 0; i < entries.length; i += _batchUpdateStocksConcurrency) {
      final end = (i + _batchUpdateStocksConcurrency < entries.length)
          ? i + _batchUpdateStocksConcurrency
          : entries.length;
      await Future.wait([
        for (var j = i; j < end; j++)
          updateOne(
            entries[j].key,
            entries[j].value.currentStock,
            entries[j].value.rsdQty,
          ),
      ], eagerError: true);
    }
  }

  /// One deduction of a stock at a time: two at once would both read the same
  /// quantity, and together take more than there is.
  static final Map<String, Lock> _deductLocks = {};

  @override
  Future<Map<String, double>> batchDeductStocks(
    Map<String, double> deltaByStockId,
  ) async {
    if (deltaByStockId.isEmpty) return const {};

    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized: batchDeductStocks');
      throw StateError('Ditto not initialized: batchDeductStocks');
    }

    final taken = <String, double>{for (final id in deltaByStockId.keys) id: 0};

    // Atomic COUNTER INCREMENT (milli) + register dual-write for old clients.
    Future<void> deductOne(String stockId, double delta) async {
      if (delta <= 0) return;
      final data = await _selectStockRaw(stockId);
      if (data == null) {
        talker.warning(
          'batchDeductStocks: missing stock $stockId, skip delta=$delta',
        );
        return;
      }
      final available = await _ensureAndReconcileStockMilli(
        stockId: stockId,
        data: data,
      );
      final deduct = clampDeductMilli(
        availableMilli: available,
        deductMilli: toMilli(delta),
      );
      if (deduct <= 0) {
        await _dualWriteRegistersFromMilli(stockId: stockId, milli: available);
        return;
      }
      await _incrementStockMilli(stockId: stockId, deltaMilli: -deduct);
      taken[stockId] = fromMilli(deduct);
      await _dualWriteRegistersFromMilli(
        stockId: stockId,
        milli: available - deduct,
      );
    }

    Object? failure;
    StackTrace? failedAt;
    Future<void> deduct(MapEntry<String, double> entry) async {
      try {
        await _deductLocks
            .putIfAbsent(entry.key, Lock.new)
            .synchronized(() => deductOne(entry.key, entry.value));
      } catch (e, s) {
        failure ??= e;
        failedAt ??= s;
      }
    }

    final entries = deltaByStockId.entries.toList();
    for (var i = 0; i < entries.length; i += _batchUpdateStocksConcurrency) {
      final end = (i + _batchUpdateStocksConcurrency < entries.length)
          ? i + _batchUpdateStocksConcurrency
          : entries.length;
      await Future.wait([for (var j = i; j < end; j++) deduct(entries[j])]);
    }
    if (failure case final cause?) {
      Error.throwWithStackTrace(
        StockDeductionException(taken: taken, cause: cause),
        failedAt!,
      );
    }
    return taken;
  }

  @override
  Future<Stock> saveStock({
    Variant? variant,
    required double rsdQty,
    required String productId,
    required String variantId,
    required String branchId,
    String? id,
    required double currentStock,
    required double value,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw Exception('Ditto not initialized:7');
    }
    final stockId = id ?? const Uuid().v4();
    final stock = Stock(
      id: stockId,
      rsdQty: rsdQty,
      branchId: branchId,
      currentStock: currentStock,
      value: value,
      active: true,
      lastTouched: DateTime.now().toUtc(),
      ebmSynced: false,
      initialStock: currentStock,
      showLowStockAlert: true,
      canTrackingStock: true,
      lowStock: 0,
    );
    // Registers only in DOCUMENTS — never put milli in the JSON map (would be a register).
    await ditto.store.execute(
      "INSERT INTO stocks DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE",
      arguments: {'doc': stock.toJson()},
    );
    await seedStockMilliIfAbsentOnStore(
      ditto.store,
      stockId: stockId,
      qty: currentStock,
    );
    // Ditto only — `stocks` is in data-connector's SYNC_TABLES, so Supabase
    // still receives this without a Brick mirror.
    return stock;
  }

  @override
  Future<List<InventoryRequest>> requests({required String requestId}) async {
    final ditto = dittoHandle;
    if (ditto == null) {
      throw Exception('Ditto not initialized:7');
    }

    final result = await ditto.store.execute(
      'SELECT * FROM stock_requests WHERE _id = :requestId',
      arguments: {'requestId': requestId},
    );

    return [
      for (final item in result.items)
        inventoryRequestFromDitto(Map<String, dynamic>.from(item.value as Map)),
    ];
  }

  @override
  Stream<List<InventoryRequest>> requestsStream({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  }) {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized');
      return Stream.value([]);
    }

    // Use a basic query for stock requests where we are the main branch (supplier)
    String query =
        'SELECT * FROM stock_requests WHERE mainBranchId = :branchId';
    final arguments = {
      'branchId': branchId,
      'status': filter,
      'limit': transferTabFetchLimit(filter, limit),
    };

    // Add status filter if provided
    // When 'pending' is selected, include 'pending', 'processing' (in
    // production, modified UI) and 'partiallyApproved' (lines still to send).
    query += stockRequestStatusClause(filter, openIncludesPartial: true);

    // Add ordering and limit
    query += ' ORDER BY createdAt DESC LIMIT :limit';

    // Register subscription. Handles are kept so cancelling the stream drops
    // them; each requester branch is subscribed once while it is in the
    // result, not on every change.
    final prepared = prepareDqlSyncSubscription(query, arguments);
    final SyncSubscription requestsSubscription = ditto.sync
        .registerSubscription(prepared.dql, arguments: prepared.arguments);
    final feed = KeyedObserverFeed<InventoryRequest>(
      cancelSubscription: requestsSubscription.cancel,
      subscriptions: KeyedSyncSubscriptions((branchId) {
        final preparedBranch = prepareDqlSyncSubscription(
          "SELECT * FROM branches WHERE _id = :id",
          {'id': branchId},
        );
        return ditto.sync
            .registerSubscription(
              preparedBranch.dql,
              arguments: preparedBranch.arguments,
            )
            .cancel;
      }),
      // Requester branch details, synced to this device while listed.
      keyOf: (request) => request.subBranchId,
      resolve: (request, subBranchId) async {
        talker.info('Fetching branch details for subBranchId: $subBranchId');
        final branchResult = await ditto.store.execute(
          'SELECT * FROM branches WHERE _id = :id',
          arguments: {'id': subBranchId},
        );
        if (branchResult.items.isNotEmpty) {
          talker.info('Branch found for $subBranchId');
          request.branch = Branch.fromMap(
            Map<String, dynamic>.from(branchResult.items.first.value),
          );
        } else {
          talker.error('Branch NOT found for $subBranchId');
        }
      },
      onError: (e) => talker.error('Error processing requests stream: $e'),
    );

    final observer = registerTrackedObserver(
      ditto: ditto,
      name: 'stockRequestsIncoming',
      collection: 'stock_requests',
      query: query,
      arguments: arguments,
      onChange: (QueryResult queryResult) => feed.emit(
        () => [
          for (final item in queryResult.items)
            inventoryRequestFromDitto(Map<String, dynamic>.from(item.value)),
        ].where((r) => matchesTransferTab(r, filter)).take(limit).toList(),
      ),
    );
    feed.cancelObserver = observer.cancel;

    return feed.stream;
  }

  @override
  Stream<List<InventoryRequest>> requestsStreamOutgoing({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  }) {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized');
      return Stream.value([]);
    }

    // Query for requests where we are the subBranch (requester)
    String query = 'SELECT * FROM stock_requests WHERE subBranchId = :branchId';
    // Note: 'status' isn't in arguments yet, need to add it conditionally or always
    final arguments = {
      'branchId': branchId,
      'status': filter,
      'limit': transferTabFetchLimit(filter, limit),
    };

    // Add status filter if provided
    // 'pending' is everything still open for the requester: pending,
    // processing, partly sent, and sent but not yet received (in transit).
    query += stockRequestStatusClause(
      filter,
      openIncludesPartial: true,
      openIncludesInTransit: true,
    );

    // Add ordering and limit
    query += ' ORDER BY createdAt DESC LIMIT :limit';

    // Register subscription. Handles are kept so cancelling the stream drops
    // them; each supplier branch is subscribed once while it is listed.
    final preparedOutgoing = prepareDqlSyncSubscription(query, arguments);
    final SyncSubscription requestsSubscription = ditto.sync
        .registerSubscription(
          preparedOutgoing.dql,
          arguments: preparedOutgoing.arguments,
        );
    final feed = KeyedObserverFeed<InventoryRequest>(
      cancelSubscription: requestsSubscription.cancel,
      subscriptions: KeyedSyncSubscriptions((branchId) {
        final preparedBranch = prepareDqlSyncSubscription(
          "SELECT * FROM branches WHERE _id = :id",
          {'id': branchId},
        );
        return ditto.sync
            .registerSubscription(
              preparedBranch.dql,
              arguments: preparedBranch.arguments,
            )
            .cancel;
      }),
      // Supplier branch details (mainBranchId).
      keyOf: (request) => request.mainBranchId,
      resolve: (request, mainBranchId) async {
        final branchResult = await ditto.store.execute(
          'SELECT * FROM branches WHERE _id = :id',
          arguments: {'id': mainBranchId},
        );
        if (branchResult.items.isNotEmpty) {
          request.branch = Branch.fromMap(
            Map<String, dynamic>.from(branchResult.items.first.value),
          );
        }
      },
      onError: (e) =>
          talker.error('Error processing outgoing requests stream: $e'),
    );

    final observer = registerTrackedObserver(
      ditto: ditto,
      name: 'stockRequestsOutgoing',
      collection: 'stock_requests',
      query: query,
      arguments: arguments,
      onChange: (QueryResult queryResult) => feed.emit(
        () => [
          for (final item in queryResult.items)
            inventoryRequestFromDitto(Map<String, dynamic>.from(item.value)),
        ].where((r) => matchesTransferTab(r, filter)).take(limit).toList(),
      ),
    );
    feed.cancelObserver = observer.cancel;

    return feed.stream;
  }

  @override
  Stream<List<InventoryRequest>> requestsStreamForDriver({
    required String driverUserId,
    int limit = 50,
  }) {
    final ditto = dittoService.dittoInstance;
    if (ditto == null || driverUserId.isEmpty) return Stream.value([]);

    // A driver's deliveries, whichever branch the driver is signed into.
    final query =
        'SELECT * FROM stock_requests WHERE driverUserId = :driverUserId '
        'ORDER BY createdAt DESC LIMIT $limit';
    final arguments = {'driverUserId': driverUserId};
    final prepared = prepareDqlSyncSubscription(query, arguments);
    final SyncSubscription subscription = ditto.sync.registerSubscription(
      prepared.dql,
      arguments: prepared.arguments,
    );
    final feed = KeyedObserverFeed<InventoryRequest>(
      cancelSubscription: subscription.cancel,
      subscriptions: KeyedSyncSubscriptions((branchId) {
        final preparedBranch = prepareDqlSyncSubscription(
          'SELECT * FROM branches WHERE _id = :id',
          {'id': branchId},
        );
        return ditto.sync
            .registerSubscription(
              preparedBranch.dql,
              arguments: preparedBranch.arguments,
            )
            .cancel;
      }),
      // Destination branch, for the delivery's headline.
      keyOf: (request) => request.subBranchId,
      resolve: (request, subBranchId) async {
        final branchResult = await ditto.store.execute(
          'SELECT * FROM branches WHERE _id = :id',
          arguments: {'id': subBranchId},
        );
        if (branchResult.items.isNotEmpty) {
          request.branch = Branch.fromMap(
            Map<String, dynamic>.from(branchResult.items.first.value),
          );
        }
      },
      onError: (e) => talker.error('Error in driver deliveries stream: $e'),
    );
    final observer = registerTrackedObserver(
      ditto: ditto,
      name: 'stockRequestsDriver',
      collection: 'stock_requests',
      query: query,
      arguments: arguments,
      onChange: (QueryResult queryResult) => feed.emit(
        () => [
          for (final item in queryResult.items)
            inventoryRequestFromDitto(Map<String, dynamic>.from(item.value)),
        ],
      ),
    );
    feed.cancelObserver = observer.cancel;
    return feed.stream;
  }

  @override
  Future<List<InventoryRequest>> stockRequestsToBranch({
    required String destinationBranchId,
    DateTime? start,
    DateTime? end,
    String status = 'all',
    int limit = 500,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw Exception('Ditto not initialized: stockRequestsToBranch');
    }
    if (destinationBranchId.isEmpty) return [];

    String query =
        'SELECT * FROM stock_requests WHERE subBranchId = :destinationBranchId';
    final arguments = <String, dynamic>{
      'destinationBranchId': destinationBranchId,
      'status': status,
      'limit': transferTabFetchLimit(status, limit),
    };

    query += stockRequestStatusClause(status);

    // For bounded (date-window) reports, apply the window to ALL candidates
    // before limiting, otherwise LIMIT would drop older in-window transfers.
    final bounded = start != null || end != null;
    query += bounded
        ? ' ORDER BY createdAt DESC'
        : ' ORDER BY createdAt DESC LIMIT :limit';

    final result = await ditto.store.execute(query, arguments: arguments);

    var converted = result.items
        .map(
          (item) =>
              inventoryRequestFromDitto(Map<String, dynamic>.from(item.value)),
        )
        .where((r) => matchesTransferTab(r, status))
        .toList();
    if (!bounded) converted = converted.take(limit).toList();

    if (bounded) {
      final startUtc = start?.toUtc();
      final endUtc = end?.toUtc();
      converted = converted
          .where((r) {
            final stamp = r.approvedAt ?? r.createdAt;
            // Bounded reports exclude undated rows (can't confirm the window).
            if (stamp == null) return false;
            final t = stamp.toUtc();
            if (startUtc != null && t.isBefore(startUtc)) return false;
            if (endUtc != null && t.isAfter(endUtc)) return false;
            return true;
          })
          .take(limit)
          .toList();
    }

    // Hydrate source branches, caching by mainBranchId to avoid N+1 queries.
    final branchCache = <String, Branch?>{};
    final requests = <InventoryRequest>[];
    for (final request in converted) {
      final mainId = request.mainBranchId;
      if (mainId != null && mainId.isNotEmpty) {
        Branch? branch;
        if (branchCache.containsKey(mainId)) {
          branch = branchCache[mainId];
        } else {
          try {
            final branchResult = await ditto.store.execute(
              'SELECT * FROM branches WHERE _id = :id',
              arguments: {'id': mainId},
            );
            if (branchResult.items.isNotEmpty) {
              branch = Branch.fromMap(
                Map<String, dynamic>.from(branchResult.items.first.value),
              );
            }
          } catch (e) {
            talker.warning(
              'stockRequestsToBranch: could not load source branch '
              '$mainId: $e',
            );
          }
          branchCache[mainId] = branch;
        }
        if (branch != null) request.branch = branch;
      }
      requests.add(request);
    }

    return requests;
  }

  @override
  Stream<Map<String, Stock?>> watchStocksByIds(List<String> stockIds) {
    final unique = stockIds
        .where((id) => id.trim().isNotEmpty)
        .map((id) => id.trim())
        .toSet()
        .toList();
    if (unique.isEmpty) {
      return Stream.value(const {});
    }

    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized watchStocksByIds');
        return Stream.value(const {});
      }

      final placeholders = unique
          .asMap()
          .entries
          .map((e) => ':s${e.key}')
          .join(', ');
      final arguments = <String, dynamic>{
        for (var i = 0; i < unique.length; i++) 's$i': unique[i],
      };
      final query = stockSelectWithMilliDql(
        whereClause: '_id IN ($placeholders) OR id IN ($placeholders)',
      );

      final controller = StreamController<Map<String, Stock?>>.broadcast();
      dynamic observer;

      final prepared = prepareDqlSyncSubscription(query, arguments);
      final subscription = ditto.sync.registerSubscription(
        prepared.dql,
        arguments: prepared.arguments,
      );
      observer = registerTrackedObserver(
        ditto: ditto,
        name: 'stocks_by_ids',
        collection: 'stocks',
        query: query,
        arguments: arguments,
        // A sync burst fires the observer once per changed row, and each fire
        // decoded every stock on the page and rebuilt the grid on the UI
        // thread. Only the newest result in each window is decoded, and the
        // registry times those deliveries too.
        coalesce: stockWatchCoalesceWindow,
        onChange: (QueryResult queryResult) {
          if (controller.isClosed) return;
          final out = <String, Stock?>{for (final id in unique) id: null};
          for (final doc in queryResult.items) {
            final data = Map<String, dynamic>.from(doc.value);
            final stock = stockFromDittoDocument(data);
            for (final key in <String>{
              stock.id,
              data['id']?.toString() ?? '',
              data['_id']?.toString() ?? '',
            }) {
              if (key.isNotEmpty) out[key] = stock;
            }
          }
          controller.add(out);
        },
      );

      controller.onCancel = () async {
        // The grid rebuilds this on every search, so a subscription left
        // behind would pile up for Ditto's sync to evaluate.
        subscription?.cancel();
        await observer?.cancel();
        await controller.close();
      };

      return controller.stream;
    } catch (e) {
      talker.error('Error watching stocks by ids: $e');
      return Stream.value(const {});
    }
  }

  @override
  Stream<Stock?> watchStockByVariantId({required String stockId}) {
    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized:8');
        return Stream.value(null);
      }

      final controller = StreamController<Stock?>.broadcast();
      dynamic observer;
      final stockQuery = stockSelectWithMilliDql(whereClause: 'id = :id');
      final preparedStockId = prepareDqlSyncSubscription(stockQuery, {
        'id': stockId,
      });
      final subscription = ditto.sync.registerSubscription(
        preparedStockId.dql,
        arguments: preparedStockId.arguments,
      );
      observer = registerTrackedObserver(
        ditto: ditto,
        name: 'stockByVariant',
        collection: 'stocks',
        query: stockQuery,
        arguments: {'id': stockId},
        onChange: (QueryResult queryResult) {
          if (controller.isClosed) return;

          if (queryResult.items.isNotEmpty) {
            final stockData = Map<String, dynamic>.from(
              queryResult.items.first.value,
            );
            final stock = stockFromDittoDocument(stockData);
            controller.add(stock);
          } else {
            controller.add(null);
          }
        },
      );

      controller.onCancel = () async {
        subscription?.cancel();
        await observer?.cancel();
        await controller.close();
      };

      return controller.stream;
    } catch (e) {
      talker.error('Error watching stock by variant ID: $e');
      return Stream.value(null);
    }
  }

  @override
  FutureOr<void> updateStockRequest({
    required String stockRequestId,
    DateTime? updatedAt,
    String? status,
    String? approvedBy,
    DateTime? approvedAt,
    String? deliveryNote,
    String? orderNote,
  }) async {
    final ditto = dittoHandle;
    if (ditto == null) {
      talker.error('Ditto not initialized:9');
      return;
    }

    final updateData = <String, dynamic>{};
    if (updatedAt != null) {
      updateData['updatedAt'] = updatedAt.toIso8601String();
    }
    if (status != null) {
      updateData['status'] = status;
    }
    if (approvedBy != null) {
      updateData['approvedBy'] = approvedBy;
    }
    if (approvedAt != null) {
      updateData['approvedAt'] = approvedAt.toIso8601String();
    }
    if (deliveryNote != null) {
      updateData['deliveryNote'] = deliveryNote;
    }
    if (orderNote != null) {
      updateData['orderNote'] = orderNote;
    }

    if (updateData.isNotEmpty) {
      await ditto.store.execute(
        'UPDATE stock_requests SET ${updateData.keys.map((key) => '$key = :$key').join(', ')} WHERE _id = :id',
        arguments: {...updateData, 'id': stockRequestId},
      );
    }
  }

  @override
  Future<void> updateStockRequestFields({
    required String requestId,
    required Map<String, dynamic> fields,
  }) async {
    if (fields.isEmpty) return;
    final ditto = dittoHandle;
    if (ditto == null) {
      throw Exception('Ditto not initialized: updateStockRequestFields');
    }
    await ditto.store.execute(
      'UPDATE stock_requests SET '
      '${fields.keys.map((key) => '$key = :$key').join(', ')} '
      'WHERE _id = :id',
      arguments: {...fields, 'id': requestId},
    );
  }

  @override
  Future<List<InventoryRequest>> stockRequestsForBranch({
    required String branchId,
    int limit = 200,
  }) async {
    final ditto = dittoHandle;
    if (ditto == null || branchId.isEmpty) return [];
    final byId = <String, InventoryRequest>{};
    for (final column in const ['mainBranchId', 'subBranchId']) {
      final result = await ditto.store.execute(
        'SELECT * FROM stock_requests WHERE $column = :branchId '
        'ORDER BY createdAt DESC LIMIT $limit',
        arguments: {'branchId': branchId},
      );
      for (final item in result.items) {
        final request = inventoryRequestFromDitto(
          Map<String, dynamic>.from(item.value as Map),
        );
        byId[request.id] = request;
      }
    }
    return byId.values.toList();
  }

  @override
  Future<void> updateStockRequestItem({
    required String requestId,
    required String transactionItemId,
    int? quantityApproved,

    /// Added to the stored quantityApproved, read inside the same
    /// read-modify-write, so a second approval never overwrites the first.
    int? addQuantityApproved,
    int? quantityRequested,
    bool? ignoreForReport,
  }) async {
    final ditto = dittoHandle;
    if (ditto == null) {
      talker.error('Ditto not initialized:10');
      throw Exception('Ditto not initialized:10');
    }

    try {
      // 1. Fetch the stock request
      final result = await ditto.store.execute(
        'SELECT * FROM stock_requests WHERE _id = :id',
        arguments: {'id': requestId},
      );

      if (result.items.isEmpty) {
        talker.error('Stock request not found: $requestId');
        return;
      }

      final requestData = Map<String, dynamic>.from(result.items.first.value);
      final List<dynamic> transactionItems = List.from(
        requestData['transactionItems'] ?? [],
      );

      bool itemFound = false;
      int? approvedTotal = quantityApproved;
      final updatedItems = transactionItems.map((item) {
        final itemMap = Map<String, dynamic>.from(item);
        if (itemMap['id'] == transactionItemId) {
          itemFound = true;
          if (quantityApproved != null) {
            itemMap['quantityApproved'] = quantityApproved;
          }
          if (addQuantityApproved != null && addQuantityApproved != 0) {
            final stored = (itemMap['quantityApproved'] as num?)?.toInt() ?? 0;
            approvedTotal = stored + addQuantityApproved;
            itemMap['quantityApproved'] = approvedTotal;
          }
          if (quantityRequested != null) {
            itemMap['qty'] = quantityRequested;
            itemMap['quantityRequested'] = quantityRequested;
          }
        }
        return itemMap;
      }).toList();

      if (!itemFound) {
        talker.warning('Item not found in stock request: $transactionItemId');
        return;
      }

      // 2. Update stock request with modified items
      await ditto.store.execute(
        'UPDATE stock_requests SET transactionItems = :items WHERE _id = :id',
        arguments: {'items': updatedItems, 'id': requestId},
      );

      // 3. Update the actual transaction item in the table
      if (quantityRequested != null) {
        await ditto.store.execute(
          'UPDATE transaction_items SET qty = :qty, quantityRequested = :qty WHERE _id = :id',
          arguments: {'qty': quantityRequested, 'id': transactionItemId},
        );
      }
      if (approvedTotal != null) {
        await ditto.store.execute(
          'UPDATE transaction_items SET quantityApproved = :quantityApproved WHERE _id = :id',
          arguments: {
            'quantityApproved': approvedTotal,
            'id': transactionItemId,
          },
        );
      }
    } catch (e) {
      talker.error('Error updating stock request item: $e');
      rethrow;
    }
  }
}
