// Submitting a stock recount must apply `counted - what the system showed when
// it was counted`, so sales made between counting and Submit survive (the site
// keeps selling while head office recounts). Runs the real
// `CapellaStockRecountMixin.submitRecount` against a real local Ditto store in
// DQL_STRICT_MODE; skips unless LIBDITTOFFI_PATH points at the native library:
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/stock_recount_submit_ditto_test.dart
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/sync/capella/mixins/stock_mixin.dart';
import 'package:flipper_models/sync/capella/mixins/stock_recount_mixin.dart';
import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:brick_offline_first_with_supabase/brick_offline_first_with_supabase.dart';
import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:brick_core/query.dart';
import 'package:supabase_models/brick/models/stock.model.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:talker/talker.dart';

class _FakePaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

class _FakeDittoService extends Fake implements DittoService {
  _FakeDittoService(this.ditto);
  final Ditto ditto;
  @override
  Ditto? get dittoInstance => ditto;
}

class _FakeRepository extends Fake implements Repository {
  /// Simulates the legacy Brick copy failing (db lock, disk full).
  bool failStockUpserts = false;

  @override
  Future<TModel> upsert<TModel extends OfflineFirstWithSupabaseModel>(
    TModel instance, {
    OfflineFirstUpsertPolicy policy = OfflineFirstUpsertPolicy.optimisticLocal,
    Query? query,
    bool skipDittoSync = false,
  }) async {
    if (failStockUpserts && instance is Stock) {
      throw StateError('brick locked');
    }
    return instance;
  }
}

class _RecountSync
    with CapellaStockMixin, CapellaStockRecountMixin
    implements DatabaseSyncInterface {
  _RecountSync(this._service);
  final DittoService _service;

  @override
  DittoService get dittoService => _service;

  @override
  final _FakeRepository repository = _FakeRepository();

  @override
  final Talker talker = Talker();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  final skip = hasDitto
      ? false
      : 'set LIBDITTOFFI_PATH to run against a real Ditto store';

  late Directory dir;
  late Ditto ditto;
  late _RecountSync sync;

  Future<void> seedStock(String id, double qty) async {
    await ditto.store.execute(
      'INSERT INTO stocks DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {
        'doc': {
          '_id': id,
          'id': id,
          'branchId': 'b1',
          'currentStock': qty,
          'rsdQty': qty,
        },
      },
    );
    await seedStockMilliIfAbsentOnStore(ditto.store, stockId: id, qty: qty);
  }

  Future<void> seedRecount({
    required String stockId,
    required double previous,
    required double counted,
  }) async {
    await ditto.store.execute(
      'INSERT INTO stock_recounts DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {
        'doc': {
          '_id': 'r1',
          'id': 'r1',
          'branchId': 'b1',
          'status': 'draft',
          'createdAt': DateTime.now().toUtc().toIso8601String(),
          'totalItemsCounted': 1,
        },
      },
    );
    await ditto.store.execute(
      'INSERT INTO stock_recount_items DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {
        'doc': {
          '_id': 'i1',
          'id': 'i1',
          'branchId': 'b1',
          'recountId': 'r1',
          'variantId': 'v-none',
          'stockId': stockId,
          'productName': 'Beer',
          'previousQuantity': previous,
          'countedQuantity': counted,
          'difference': counted - previous,
          'createdAt': DateTime.now().toUtc().toIso8601String(),
        },
      },
    );
  }

  Future<({double counter, double register})?> read(String id) async {
    final r = await ditto.store.execute(
      stockSelectWithMilliDql(whereClause: '_id = :id'),
      arguments: {'id': id},
    );
    if (r.items.isEmpty) return null;
    final doc = Map<String, dynamic>.from(r.items.single.value);
    return (
      counter: fromMilli(parseStockMilli(doc[stockCurrentStockMilliField])!),
      register: (doc['currentStock'] as num).toDouble(),
    );
  }

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_recount_submit');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeef1',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    sync = _RecountSync(_FakeDittoService(ditto));
  });

  tearDown(() async {
    if (!hasDitto) return;
    await ditto.close();
    await dir.delete(recursive: true);
  });

  test(
    'counted 12 when system showed 10, 3 sold since: ends on 9 not 12',
    skip: skip,
    () async {
      await seedStock('s1', 10);
      await seedRecount(stockId: 's1', previous: 10, counted: 12);
      await sync.batchDeductStocks({'s1': 3});

      final submitted = await sync.submitRecount(recountId: 'r1');

      expect(submitted.status, 'submitted');
      final s = (await read('s1'))!;
      expect(s.counter, 9);
      expect(s.register, 9);
    },
  );

  test('no variance and a sale since: the sale stays', skip: skip, () async {
    await seedStock('s1', 10);
    await seedRecount(stockId: 's1', previous: 10, counted: 10);
    await sync.batchDeductStocks({'s1': 3});

    await sync.submitRecount(recountId: 'r1');

    expect((await read('s1'))!.counter, 7);
  });

  test(
    'no sale since: lands exactly on the counted quantity',
    skip: skip,
    () async {
      await seedStock('s1', 10);
      await seedRecount(stockId: 's1', previous: 10, counted: 4);

      await sync.submitRecount(recountId: 'r1');

      final s = (await read('s1'))!;
      expect(s.counter, 4);
      expect(s.register, 4);
    },
  );

  test(
    'a stock row that does not exist yet is created at the count',
    skip: skip,
    () async {
      await seedRecount(stockId: 'new-stock', previous: 0, counted: 6);

      await sync.submitRecount(recountId: 'r1');

      final s = (await read('new-stock'))!;
      expect(s.counter, 6);
      expect(s.register, 6);
    },
  );

  test(
    'resuming after a failure applies each item once: an item already applied '
    'is not written again',
    skip: skip,
    () async {
      await seedStock('s1', 10);
      await seedRecount(stockId: 's1', previous: 10, counted: 12);
      // An earlier submit applied this item (+2 -> 12) and stamped it, then the
      // device died before the recount left draft.
      await ditto.store.execute(
        'UPDATE stocks SET currentStock = 12 WHERE _id = :id',
        arguments: {'id': 's1'},
      );
      await ditto.store.execute(
        stockIncrementMilliDql(),
        arguments: {'delta': 2000, 'stockId': 's1'},
      );
      await ditto.store.execute(
        'UPDATE stock_recount_items SET stockAppliedAt = :now WHERE _id = :id',
        arguments: {
          'now': DateTime.now().toUtc().toIso8601String(),
          'id': 'i1',
        },
      );
      await sync.batchDeductStocks({'s1': 1}); // a sale since: 11

      final submitted = await sync.submitRecount(recountId: 'r1');

      expect(submitted.status, 'submitted');
      expect((await read('s1'))!.counter, 11, reason: 'no second +2');
    },
  );

  test('a normal submit stamps the item as applied', skip: skip, () async {
    await seedStock('s1', 10);
    await seedRecount(stockId: 's1', previous: 10, counted: 12);

    await sync.submitRecount(recountId: 'r1');

    final r = await ditto.store.execute(
      'SELECT * FROM stock_recount_items WHERE _id = :id',
      arguments: {'id': 'i1'},
    );
    final doc = Map<String, dynamic>.from(r.items.single.value);
    expect(doc['stockAppliedAt'], isNotNull);
  });

  test(
    'a failing Brick mirror does not undo the stamp: the retry applies nothing',
    skip: skip,
    () async {
      await seedStock('s1', 10);
      await seedRecount(stockId: 's1', previous: 10, counted: 12);
      sync.repository.failStockUpserts = true;

      await sync.submitRecount(recountId: 'r1');

      expect((await read('s1'))!.counter, 12);
      final r = await ditto.store.execute(
        'SELECT * FROM stock_recount_items WHERE _id = :id',
        arguments: {'id': 'i1'},
      );
      expect(
        Map<String, dynamic>.from(r.items.single.value)['stockAppliedAt'],
        isNotNull,
      );
    },
  );

  test(
    'a row the recount created is not doubled when the Brick mirror fails',
    skip: skip,
    () async {
      await seedRecount(stockId: 'new-stock', previous: 0, counted: 6);
      sync.repository.failStockUpserts = true;

      await sync.submitRecount(recountId: 'r1');

      expect((await read('new-stock'))!.counter, 6);
    },
  );

  test(
    'changing a count after an applied submit clears the stamps so the new '
    'count is applied',
    skip: skip,
    () async {
      await ditto.store.execute(
        'INSERT INTO variants DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
        arguments: {
          'doc': {
            '_id': 'v1',
            'id': 'v1',
            'name': 'Beer',
            'branchId': 'b1',
            'stockId': 's1',
            // Skips the RRA leg (debug builds run it), which needs identifiers.
            'itemTyCd': '3',
          },
        },
      );
      await seedStock('s1', 10);
      await seedRecount(stockId: 's1', previous: 10, counted: 12);
      await ditto.store.execute(
        'UPDATE stock_recount_items SET variantId = :v WHERE _id = :id',
        arguments: {'v': 'v1', 'id': 'i1'},
      );
      // An earlier submit applied the old count (+2 -> 12) and stamped it.
      await ditto.store.execute(
        stockIncrementMilliDql(),
        arguments: {'delta': 2000, 'stockId': 's1'},
      );
      await ditto.store.execute(
        stockDualWriteRegistersDql(),
        arguments: {'stockId': 's1', ...stockRegisterWriteArgs(12000)},
      );
      await ditto.store.execute(
        'UPDATE stock_recount_items SET stockAppliedAt = :now, '
        'rraAppliedAt = :now WHERE _id = :id',
        arguments: {
          'now': DateTime.now().toUtc().toIso8601String(),
          'id': 'i1',
        },
      );

      // The operator corrects the count to 9 while the system shows 12.
      await sync.addOrUpdateRecountItem(
        recountId: 'r1',
        variantId: 'v1',
        countedQuantity: 9,
      );
      var r = await ditto.store.execute(
        'SELECT * FROM stock_recount_items WHERE _id = :id',
        arguments: {'id': 'i1'},
      );
      var doc = Map<String, dynamic>.from(r.items.single.value);
      expect(doc['stockAppliedAt'], isNull);
      expect(doc['rraAppliedAt'], isNull);
      expect(doc['previousQuantity'], 12, reason: 'baseline is on hand now');

      await sync.submitRecount(recountId: 'r1');

      expect((await read('s1'))!.counter, 9);
    },
  );
}
