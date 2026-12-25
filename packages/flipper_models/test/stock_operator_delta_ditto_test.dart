// An operator-set quantity (product editor, stock recount) must be applied as
// the change from what the operator SAW, not as an absolute overwrite, so sales
// made on another till in the meantime survive. Runs the real
// `CapellaStockMixin.updateStock` / `batchDeductStocks` against a real local
// Ditto store in DQL_STRICT_MODE; skips unless LIBDITTOFFI_PATH points at the
// native library:
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/stock_operator_delta_ditto_test.dart
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/sync/capella/mixins/sale_line_claim_mixin.dart';
import 'package:flipper_models/sync/capella/mixins/stock_mixin.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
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

class _StockSync with CapellaStockMixin, CapellaSaleLineClaimMixin {
  _StockSync(this._service);
  final DittoService _service;

  @override
  DittoService get dittoService => _service;

  @override
  Repository get repository => throw UnimplementedError();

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
  late _StockSync sync;

  Future<void> seed(double qty) async {
    await ditto.store.execute(
      'INSERT INTO stocks DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {
        'doc': {
          '_id': 's1',
          'id': 's1',
          'branchId': 'b1',
          'currentStock': qty,
          'rsdQty': qty,
        },
      },
    );
    await seedStockMilliIfAbsentOnStore(ditto.store, stockId: 's1', qty: qty);
  }

  Future<({double counter, double register, double rsd})> read() async {
    final r = await ditto.store.execute(
      stockSelectWithMilliDql(whereClause: '_id = :id'),
      arguments: {'id': 's1'},
    );
    final doc = Map<String, dynamic>.from(r.items.single.value);
    return (
      counter: fromMilli(parseStockMilli(doc[stockCurrentStockMilliField])!),
      register: (doc['currentStock'] as num).toDouble(),
      rsd: (doc['rsdQty'] as num).toDouble(),
    );
  }

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_stock_operator_delta');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeef0',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    sync = _StockSync(_FakeDittoService(ditto));
  });

  tearDown(() async {
    if (!hasDitto) return;
    await ditto.close();
    await dir.delete(recursive: true);
  });

  test(
    'editor set 10 -> 12 after the site sold 3 lands on 9, not 12',
    skip: skip,
    () async {
      await seed(10);
      // The site sells 3 while the editor (opened at 10) is still open.
      await sync.batchDeductStocks({'s1': 3});

      await sync.updateStock(
        stockId: 's1',
        currentStock: 12,
        rsdQty: 12,
        observedQty: 10,
      );

      final s = await read();
      expect(s.counter, 9, reason: '7 on hand + the operator’s +2');
      expect(s.register, 9);
      expect(s.rsd, 9);
    },
  );

  test(
    'without observedQty the set stays absolute (new items)',
    skip: skip,
    () async {
      await seed(10);
      await sync.batchDeductStocks({'s1': 3});

      await sync.updateStock(stockId: 's1', currentStock: 12, rsdQty: 12);

      final s = await read();
      expect(s.counter, 12);
      expect(s.register, 12);
    },
  );

  test(
    'recount that matches what the system showed changes nothing',
    skip: skip,
    () async {
      await seed(10);
      await sync.batchDeductStocks({'s1': 3});

      // Counted 10 when the system showed 10: no variance, so the sale stays.
      await sync.updateStock(
        stockId: 's1',
        currentStock: 10,
        observedQty: 10,
        ebmSynced: false,
      );

      final s = await read();
      expect(s.counter, 7);
      expect(s.register, 7);
    },
  );

  test(
    'a shortage larger than what is left clamps at zero, never negative',
    skip: skip,
    () async {
      await seed(10);
      await sync.batchDeductStocks({'s1': 8});

      // Counted 0 when the system showed 10, but only 2 are left now.
      await sync.updateStock(stockId: 's1', currentStock: 0, observedQty: 10);

      final s = await read();
      expect(s.counter, 0);
      expect(s.register, 0);
    },
  );

  test('a deduction says what it really took', skip: skip, () async {
    await seed(10);
    expect(await sync.batchDeductStocks({'s1': 4, 'gone': 2}), {
      's1': 4,
      'gone': 0,
    });
    expect(await sync.batchDeductStocks({'s1': 8}), {'s1': 6});
    expect(await sync.batchDeductStocks({'s1': 1}), {'s1': 0});
    expect(await sync.batchDeductStocks({}), isEmpty);
  });

  test(
    'two deductions at once never take more than there is',
    skip: skip,
    () async {
      await seed(2);
      final taken = await Future.wait([
        sync.batchDeductStocks({'s1': 2}),
        sync.batchDeductStocks({'s1': 2}),
      ]);
      expect(taken, [
        {'s1': 2},
        {'s1': 0},
      ]);
      expect((await read()).counter, 0);
    },
  );

  test(
    'one stock failing does not hide what the others gave',
    skip: skip,
    () async {
      await seed(10);
      await ditto.store.execute(
        'INSERT INTO stocks DOCUMENTS (:doc)',
        arguments: {
          'doc': {'_id': 's2', 'id': 's2', 'currentStock': 3, 'rsdQty': 3},
        },
      );
      await expectLater(
        // Not a quantity: this one cannot be written.
        sync.batchDeductStocks({'s1': 4, 's2': double.nan}),
        throwsA(
          isA<StockDeductionException>()
              .having((e) => e.taken, 'taken', {'s1': 4, 's2': 0})
              .having((e) => '$e', 'text', contains('not fully deducted')),
        ),
      );
      expect((await read()).counter, 6);
    },
  );

  test(
    'two operator edits in a row each apply their own change',
    skip: skip,
    () async {
      await seed(10);
      await sync.updateStock(stockId: 's1', currentStock: 15, observedQty: 10);
      await sync.batchDeductStocks({'s1': 5});
      // Second save in the same editor session observes the first save (15).
      await sync.updateStock(stockId: 's1', currentStock: 20, observedQty: 15);

      final s = await read();
      expect(s.counter, 15, reason: '10 +5 −5 sold +5');
    },
  );

  group('counter is the truth when the register only lags', () {
    Future<void> setRegisterPair(double qty, {int? stamp}) async {
      await ditto.store.execute(
        'UPDATE stocks SET currentStock = :q, rsdQty = :q'
        '${stamp == null ? '' : ', $stockQtyStampField = :stamp'} '
        'WHERE _id = :id',
        arguments: {'q': qty, 'id': 's1', if (stamp != null) 'stamp': stamp},
      );
    }

    test(
      'another till sold 3 (counter synced, register still 10): the next sale '
      'lands on 6, not 9',
      skip: skip,
      () async {
        await seed(10);
        // This till's last write: register pair 10 / stamp 10000.
        await setRegisterPair(10, stamp: 10000);
        // Till B's sale reached the counter but not this register.
        await ditto.store.execute(
          stockIncrementMilliDql(),
          arguments: {'delta': -3000, 'stockId': 's1'},
        );

        await sync.batchDeductStocks({'s1': 1});

        final s = await read();
        expect(s.counter, 6, reason: '10 - 3 (till B) - 1');
        expect(s.register, 6);
      },
    );

    test(
      'head office added 5 (counter synced, register still 10): the next sale '
      'keeps the 5',
      skip: skip,
      () async {
        await seed(10);
        await setRegisterPair(10, stamp: 10000);
        await ditto.store.execute(
          stockIncrementMilliDql(),
          arguments: {'delta': 5000, 'stockId': 's1'},
        );

        await sync.batchDeductStocks({'s1': 1});

        expect((await read()).counter, 14);
      },
    );

    test(
      'an older till moved the register: that change still wins',
      skip: skip,
      () async {
        await seed(10);
        await setRegisterPair(10, stamp: 10000);
        // Older till: sets the register only, so the stamp no longer matches.
        await setRegisterPair(5);

        await sync.batchDeductStocks({'s1': 1});

        expect((await read()).counter, 4);
      },
    );

    test(
      'every write leaves the register and its stamp in step',
      skip: skip,
      () async {
        await seed(10);
        await sync.batchDeductStocks({'s1': 2});
        var r = await ditto.store.execute(
          'SELECT * FROM stocks WHERE _id = :id',
          arguments: {'id': 's1'},
        );
        var doc = Map<String, dynamic>.from(r.items.single.value);
        expect(doc[stockQtyStampField], 8000);

        await sync.updateStock(stockId: 's1', currentStock: 11, observedQty: 8);
        r = await ditto.store.execute(
          'SELECT * FROM stocks WHERE _id = :id',
          arguments: {'id': 's1'},
        );
        doc = Map<String, dynamic>.from(r.items.single.value);
        expect(doc[stockQtyStampField], 11000);
        expect((await read()).register, 11);
      },
    );

    test(
      'oversell on a stale read: deduct stops at what is on hand, never '
      'negative, and keeps the other till\'s sale',
      skip: skip,
      () async {
        await seed(5);
        await setRegisterPair(5, stamp: 5000);
        // Another till sold 3 meanwhile (2 left); this till still reads 5.
        await ditto.store.execute(
          stockIncrementMilliDql(),
          arguments: {'delta': -3000, 'stockId': 's1'},
        );

        // The sale sells 4 with "allow selling below stock": 2 are really there.
        await sync.batchDeductStocks({'s1': 4});

        final s = await read();
        expect(s.counter, 0, reason: 'clamped at what was on hand');
        expect(s.register, 0);
      },
    );

    test('oversell at zero stock stays at zero', skip: skip, () async {
      await seed(0);

      await sync.batchDeductStocks({'s1': 3});

      final s = await read();
      expect(s.counter, 0);
      expect(s.register, 0);
    });
  });

  group('sale line claims (real Ditto)', () {
    Future<void> line(String id, {Map<String, dynamic> extra = const {}}) =>
        ditto.store.execute(
          'INSERT INTO transaction_items DOCUMENTS (:doc) '
          'ON ID CONFLICT DO UPDATE',
          arguments: {
            'doc': {'_id': id, 'id': id, 'qty': 1, ...extra},
          },
        );

    test('only the first claim wins', skip: skip, () async {
      await line('l1');
      await line('l2');

      expect(await sync.claimSaleLineStockDeduction(['l1', 'l2']), {
        'l1',
        'l2',
      });
      expect(await sync.claimSaleLineStockDeduction(['l1', 'l2']), isEmpty);
    });

    test(
      'concurrent attempts split nothing: one gets the line',
      skip: skip,
      () async {
        await line('l1');

        final results = await Future.wait([
          sync.claimSaleLineStockDeduction(['l1']),
          sync.claimSaleLineStockDeduction(['l1']),
          sync.claimSaleLineStockDeduction(['l1']),
        ]);

        expect(results.expand((r) => r).length, 1);
      },
    );

    test('a released claim can be taken again', skip: skip, () async {
      await line('l1');
      await sync.claimSaleLineStockDeduction(['l1']);
      await sync.releaseSaleLineStockDeduction(['l1']);

      expect(await sync.claimSaleLineStockDeduction(['l1']), {'l1'});
    });

    test(
      'a line that is not stored has nothing to guard',
      skip: skip,
      () async {
        // Empty mutation here means "no such document", not "already claimed":
        // the caller still deducts it, as before the claim existed.
        expect(await sync.claimSaleLineStockDeduction(['ghost']), {'ghost'});
      },
    );
  });
}
