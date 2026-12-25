// The Review Queue banner sits on the POS sales screen, so its stream is
// rebuilt every time that screen mounts: back from Books, and after a branch
// switch. Registering its Ditto observer is a synchronous FFI call, and on a
// Windows till it froze the sales screen for 13 s (`obs-open:
// reviewQueueTransactionsStream`). The stream now shows its rows first,
// registers after the paint, and shares the observer like open tickets do.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/review_queue_shared_observer_test.dart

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

/// Capella's real review-queue stream, on a fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  final Object fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  final Talker talker = Talker();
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

class _Ditto {
  _Ditto(this.store);

  final FakeDittoStore store;
  final sync = FakeDittoSync();
}

const _branch = 'branch-1';

/// The review query's own clause, to fail its reads and nothing else.
const _reviewClause = 'status = :pendingReview';

Map<String, dynamic> _ticket(String id) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'agentId': 'agent-1',
  'status': PENDING_REVIEW,
  'ticketName': 'Table $id',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': 500,
  'cashReceived': 500,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-24T12:00:00.000Z',
  'updatedAt': '2026-12-24T12:00:00.000Z',
  'lastTouched': '2026-12-24T12:00:00.000Z',
};

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  setUp(() {
    ditto = FakeDitto();
    capella = _Capella(ditto);
  });

  tearDown(() => sharedStoreObservers.clear());

  Stream<List<ITransaction>> queue([_Capella? on]) =>
      (on ?? capella).reviewQueueTransactionsStream(
        branchId: _branch,
        removeAdjustmentTransactions: true,
        forceRealData: true,
        skipOriginalTransactionCheck: false,
      );

  Future<List<String>> nextIds(
    StreamQueue<List<ITransaction>> q, [
    bool Function(List<String>) test = _any,
  ]) async {
    while (true) {
      final ids = [
        for (final t in await q.next.timeout(const Duration(seconds: 5))) t.id,
      ];
      if (test(ids)) return ids;
    }
  }

  Future<void> observerLive(FakeDittoStore store) async {
    for (var i = 0; i < 100 && store.liveObserverCount == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> insert(FakeDittoStore store, String id) => store.execute(
    'INSERT INTO transactions DOCUMENTS (:doc)',
    arguments: {'doc': _ticket(id)},
  );

  test(
    'the sales screen coming back rejoins the registered observer',
    () async {
      ditto.store.seed('transactions', _ticket('t1'));

      final first = StreamQueue(queue());
      expect(await nextIds(first), ['t1']);
      await observerLive(ditto.store);
      expect(ditto.store.liveObserverCount, 1);

      // Back from Books: the banner's stream is cancelled and listened again.
      await first.cancel();
      final again = StreamQueue(queue());
      expect(await nextIds(again), ['t1']);
      expect(
        ditto.store.liveObserverCount,
        1,
        reason: 'registering again is the call that froze the sales screen',
      );

      await insert(ditto.store, 't2');
      expect(
        await nextIds(again, (ids) => ids.length == 2),
        unorderedEquals(['t1', 't2']),
      );

      await again.cancel();
      expect(
        ditto.store.liveObserverCount,
        1,
        reason: 'kept for the POS linger after the banner goes',
      );
    },
  );

  test('a failed first read still goes live', () async {
    ditto.store
      ..failOn = _reviewClause
      ..failOnTimes = 1;

    final q = StreamQueue(queue());
    // Asking for the first change is what makes the queue listen.
    final firstTickets = nextIds(q, (ids) => ids.isNotEmpty);
    await observerLive(ditto.store);
    expect(ditto.store.liveObserverCount, 1);

    await insert(ditto.store, 't1');
    expect(await firstTickets, ['t1']);

    await q.cancel();
  });

  test('a failed observer keeps the tickets already shown', () async {
    final broken = _Ditto(_BrokenObserverStore());
    broken.store.seed('transactions', _ticket('t1'));
    final seen = <List<String>>[];
    final sub = queue(
      _Capella(broken),
    ).listen((list) => seen.add([for (final t in list) t.id]));

    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(seen, [
      ['t1'],
    ], reason: 'no empty list after the rows are out');

    await sub.cancel();
  });

  test('nothing read and no observer shows an empty queue', () async {
    final broken = _Ditto(_BrokenObserverStore())..store.failOn = _reviewClause;
    final seen = <List<String>>[];
    final sub = queue(
      _Capella(broken),
    ).listen((list) => seen.add([for (final t in list) t.id]));

    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(seen, [<String>[]], reason: 'the banner must not wait forever');

    await sub.cancel();
  });
}

bool _any(List<String> _) => true;
