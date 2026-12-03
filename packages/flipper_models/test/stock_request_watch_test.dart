import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/stock_request_watch_mixin.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ditto.dart';

class _Sync with CapellaStockRequestWatchMixin {
  _Sync(this.fake);

  final FakeDitto? fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakeDitto ditto;
  late _Sync sync;

  setUp(() {
    ditto = FakeDitto();
    sync = _Sync(ditto);
  });

  Future<void> write(Map<String, dynamic> doc) => ditto.store.execute(
    'INSERT INTO stock_requests DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
    arguments: {'doc': doc},
  );

  test('follows one request as it changes, then lets go', () async {
    final seen = <InventoryRequest?>[];
    final sub = sync.requestStream(requestId: 'req-1').listen(seen.add);
    expect(ditto.sync.live, hasLength(1));
    expect(ditto.sync.registered.single.arguments, containsPair('id', 'req-1'));

    await write({
      '_id': 'req-1',
      'id': 'req-1',
      'mainBranchId': 'A',
      'subBranchId': 'B',
      'status': 'pending',
    });
    await pumpEventQueue();
    expect(seen.last?.id, 'req-1');
    expect(seen.last?.status, 'pending');

    await write({'_id': 'req-1', 'status': 'approved'});
    await pumpEventQueue();
    expect(seen.last?.status, 'approved');

    // Another request changing does not wake this page with a wrong row.
    await write({'_id': 'req-2', 'id': 'req-2', 'status': 'voided'});
    await pumpEventQueue();
    expect(seen.whereType<InventoryRequest>().map((r) => r.id).toSet(), {
      'req-1',
    });

    await sub.cancel();
    expect(ditto.sync.live, isEmpty);
    expect(ditto.store.liveObserverCount, 0);
  });

  test('no Ditto, or no id: one null and done', () async {
    expect(await _Sync(null).requestStream(requestId: 'req-1').toList(), [
      null,
    ]);
    expect(await sync.requestStream(requestId: '').toList(), [null]);
    expect(ditto.sync.registered, isEmpty);
  });
}
