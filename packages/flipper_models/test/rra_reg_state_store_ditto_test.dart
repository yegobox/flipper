// DittoRraRegStateStore against a real local Ditto store in DQL_STRICT_MODE,
// as production runs it. `flutter test` has no Ditto native library, so these
// skip unless LIBDITTOFFI_PATH points at one, e.g.
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/rra_reg_state_store_ditto_test.dart
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:supabase_models/brick/models/variant.model.dart';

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

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  final skip = hasDitto
      ? false
      : 'set LIBDITTOFFI_PATH to run against a real Ditto store';

  late Directory dir;
  late Ditto ditto;
  late DittoRraRegStateStore store;
  final now = DateTime.utc(2027, 1, 1, 12);
  final cutoff = now.subtract(const Duration(days: 14));

  Future<void> insert(String collection, Map<String, dynamic> doc) =>
      ditto.store.execute(
        'INSERT INTO $collection DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
        arguments: {'doc': doc},
      );

  Future<Map<String, dynamic>> variantDoc(String id) async =>
      Map<String, dynamic>.from(
        (await ditto.store.execute(
          'SELECT * FROM variants WHERE _id = :id',
          arguments: {'id': id},
        )).items.single.value,
      );

  Future<void> variant(
    String id, {
    String branchId = 'b1',
    String? state,
    bool? stockSynchronized,
    bool? ebmSynced,
    DateTime? lastTouched,
  }) => insert('variants', {
    '_id': id,
    'id': id,
    'name': 'Item $id',
    'branchId': branchId,
    'itemCd': 'RW2CTBJ$id',
    'rraRegState': ?state,
    'stockSynchronized': ?stockSynchronized,
    'ebmSynced': ?ebmSynced,
    'lastTouched': (lastTouched ?? now).toIso8601String(),
  });

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_rra_reg_state');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeee7',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    store = DittoRraRegStateStore(ditto);
  });

  tearDown(() async {
    if (!hasDitto) return;
    await ditto.close();
    await dir.delete(recursive: true);
  });

  test('write then read; a partial write keeps the other fields', () async {
    await variant('v1', stockSynchronized: true, ebmSynced: false);
    expect(await store.read('missing'), isNull);

    await store.write('v1', state: RraRegState.pending, openingQty: 10);
    await store.write(
      'v1',
      sarNo: 42,
      stockIn: RraStockIn.sending,
      leaseBy: 'till-a',
      leaseUntil: DateTime.utc(2027, 1, 2, 9, 5),
      tin: 122010961,
      bhfId: '04',
    );
    await store.write('v1');

    final snap = (await store.read('v1'))!;
    expect(snap.state, RraRegState.pending);
    expect(snap.openingQty, 10);
    expect(snap.sarNo, 42);
    expect(snap.stockIn, RraStockIn.sending);
    expect(snap.leaseBy, 'till-a');
    expect(snap.leaseUntil, DateTime.utc(2027, 1, 2, 9, 5));
    expect(snap.stockSynchronized, isTrue);
    expect(snap.ebmSynced, isFalse);
    expect(snap.itemCd, 'RW2CTBJv1');

    await store.write(
      'v1',
      state: RraRegState.done,
      ebmSynced: true,
      stockSynchronized: false,
    );
    final done = (await store.read('v1'))!;
    expect(done.isDone, isTrue);
    expect(done.stockSynchronized, isFalse);
    expect(done.openingQty, 10);
  }, skip: skip);

  test('a full-document toFlipperJson upsert never clears them', () async {
    await variant('v1');
    await store.write(
      'v1',
      state: RraRegState.itemSaved,
      openingQty: 5,
      sarNo: 9,
    );
    // What capella writes after every save and 5 s after every sale.
    final stale = Variant(id: 'v1', name: 'Item v1 renamed', branchId: 'b1');
    await insert('variants', stale.toFlipperJson());

    final doc = await variantDoc('v1');
    expect(doc['name'], 'Item v1 renamed');
    final snap = (await store.read('v1'))!;
    expect(snap.state, RraRegState.itemSaved);
    expect(snap.openingQty, 5);
    expect(snap.sarNo, 9);
  }, skip: skip);

  test('candidates: explicit states and recent legacy items of the branch '
      'only', () async {
    await variant('pending', state: RraRegState.pending);
    await variant('saved', state: RraRegState.itemSaved);
    await variant('legacy', stockSynchronized: false);
    await variant(
      'oldLegacy',
      stockSynchronized: false,
      lastTouched: cutoff.subtract(const Duration(days: 1)),
    );
    await variant('done', state: RraRegState.done, stockSynchronized: false);
    await variant('fullLegacy', stockSynchronized: false, ebmSynced: true);
    await variant('fine', stockSynchronized: true);
    await variant('other', branchId: 'b2', state: RraRegState.pending);

    final found = await store.candidates('b1', legacyCutoff: cutoff);
    expect(found.map((c) => c.variant.id).toSet(), {
      'pending',
      'saved',
      'legacy',
    });
    final legacy = found.singleWhere((c) => c.variant.id == 'legacy');
    expect(legacy.snap.legacyHalfRegistered, isTrue);
    expect(legacy.variant.branchId, 'b1');

    expect(
      await store.candidates('b1', legacyCutoff: cutoff, limit: 2),
      hasLength(lessThanOrEqualTo(2)),
    );
  }, skip: skip);

  test('a write to a variant with no document yet stores nothing and '
      'says so; the same value again is stored', () async {
    await expectLater(
      store.write('v1', state: RraRegState.pending),
      throwsA(isA<RraCheckpointException>()),
    );
    expect(await store.read('v1'), isNull);

    await variant('v1');
    await store.write('v1', state: RraRegState.pending);
    await store.write('v1', state: RraRegState.pending);
    expect((await store.read('v1'))!.state, RraRegState.pending);
  }, skip: skip);

  test('a store that fails throws on read and on write, never reading as '
      'a missing checkpoint', () async {
    await ditto.close();
    await expectLater(
      store.read('v1'),
      throwsA(
        isA<RraCheckpointException>().having(
          (e) => e.cause,
          'cause',
          isNotNull,
        ),
      ),
    );
    await expectLater(
      store.write('v1', state: RraRegState.pending),
      throwsA(isA<RraCheckpointException>()),
    );
    // tearDown closes it again; reopen so that is harmless.
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeee7',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
  }, skip: skip);
}
