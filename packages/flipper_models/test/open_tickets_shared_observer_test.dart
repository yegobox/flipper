import 'package:async/async.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

/// Capella's real open-tickets stream, on a fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  /// A [FakeDitto], or a [_Ditto] with a broken part.
  final Object fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  final Talker talker = Talker();
}

/// A Ditto whose sync subscriptions cannot be registered.
class _BrokenSync extends FakeDittoSync {
  @override
  FakeDittoSubscription registerSubscription(
    String dql, {
    Map<String, dynamic>? arguments,
  }) => throw StateError('sync is down');
}

/// A store whose observers cannot be registered.
class _BrokenObserverStore extends FakeDittoStore {
  @override
  FakeDittoObserver registerObserver(
    String sql, {
    Map<String, dynamic>? arguments,
    required void Function(FakeDittoResult) onChange,
  }) => throw StateError('observer refused');
}

/// [FakeDitto] with either part swapped for a broken one.
class _Ditto {
  _Ditto({FakeDittoStore? store, FakeDittoSync? sync})
    : store = store ?? FakeDittoStore(),
      sync = sync ?? FakeDittoSync();

  final FakeDittoStore store;
  final FakeDittoSync sync;
}

const _branch = 'branch-1';

Map<String, dynamic> _ticket(String id, {double subTotal = 500}) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'agentId': 'agent-1',
  'status': PARKED,
  'ticketName': 'Table $id',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': subTotal,
  'cashReceived': 0,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  setUp(() {
    ditto = FakeDitto();
    capella = _Capella(ditto);
  });

  tearDown(() => sharedStoreObservers.clear());

  Stream<List<ITransaction>> tickets([_Capella? on]) =>
      (on ?? capella).openPosTicketsTransactionsStream(
        branchId: _branch,
        removeAdjustmentTransactions: true,
        forceRealData: true,
        skipOriginalTransactionCheck: false,
        restrictToCurrentAgent: false,
      );

  /// The ids in the stream's next emission that satisfies [test].
  Future<List<String>> nextIds(
    StreamQueue<List<ITransaction>> queue, [
    bool Function(List<String>) test = _any,
  ]) async {
    while (true) {
      final ids = [
        for (final t in await queue.next.timeout(const Duration(seconds: 5)))
          t.id,
      ];
      if (test(ids)) return ids;
    }
  }

  /// Waits for the stream to go live: it registers its observer only after
  /// the first read and the paint wait.
  Future<void> observerLive(FakeDittoStore store) async {
    for (var i = 0; i < 100 && store.liveObserverCount == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a rebuilt Tickets stream rejoins the registered observer', () async {
    ditto.store.seed('transactions', _ticket('t1'));

    final first = StreamQueue(tickets());
    expect(await nextIds(first), ['t1']);
    await observerLive(ditto.store);
    expect(ditto.store.liveObserverCount, 1);

    // The provider rebuilds: the old stream is cancelled, a new one listens.
    await first.cancel();
    final rebuilt = StreamQueue(tickets());

    // Seeded by its own execute, since a joiner gets no initial result.
    expect(await nextIds(rebuilt), ['t1']);
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'registering again is the synchronous call that froze tills',
    );

    // And it still hears every change through the shared observer.
    await ditto.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc)',
      arguments: {'doc': _ticket('t2')},
    );
    expect(
      await nextIds(rebuilt, (ids) => ids.length == 2),
      unorderedEquals(['t1', 't2']),
    );

    await rebuilt.cancel();
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'kept for the POS linger after the last listener leaves',
    );
  });

  test('two Tickets streams at once share one observer', () async {
    ditto.store.seed('transactions', _ticket('t1'));

    final badge = StreamQueue(tickets());
    final list = StreamQueue(tickets());
    expect(await nextIds(badge), ['t1']);
    expect(await nextIds(list), ['t1']);
    await observerLive(ditto.store);
    expect(ditto.store.liveObserverCount, 1);

    await badge.cancel();
    await list.cancel();
  });

  test(
    'a failed sync subscription keeps the tickets and the observer',
    () async {
      final broken = _Ditto(sync: _BrokenSync());
      broken.store.seed('transactions', _ticket('t1'));
      final seen = <List<String>>[];
      final queue = StreamQueue(
        tickets(_Capella(broken)).map((list) {
          seen.add([for (final t in list) t.id]);
          return list;
        }),
      );

      expect(await nextIds(queue), ['t1']);
      await observerLive(broken.store);

      // The local observer still went live, so a new ticket reaches the till.
      await broken.store.execute(
        'INSERT INTO transactions DOCUMENTS (:doc)',
        arguments: {'doc': _ticket('t2')},
      );
      expect(
        await nextIds(queue, (ids) => ids.length == 2),
        unorderedEquals(['t1', 't2']),
      );
      expect(
        seen,
        everyElement(isNotEmpty),
        reason: 'the failed subscription must not wipe the tickets',
      );
      expect(broken.store.liveObserverCount, 1);

      await queue.cancel();
    },
  );

  test('a failed observer keeps the tickets already shown', () async {
    final broken = _Ditto(store: _BrokenObserverStore());
    broken.store.seed('transactions', _ticket('t1'));
    final seen = <List<String>>[];
    final sub = tickets(
      _Capella(broken),
    ).listen((list) => seen.add([for (final t in list) t.id]));

    // Let the setup run to its end: first read, paint wait, failed observer.
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(seen, [
      ['t1'],
    ], reason: 'no empty list after the rows are out');

    await sub.cancel();
  });
}

bool _any(List<String> _) => true;
