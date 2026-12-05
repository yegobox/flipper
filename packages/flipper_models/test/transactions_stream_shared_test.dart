// The transactions stream on the shared observer: its seed read must not
// emit a second time, or emit an older snapshot, after Ditto's own initial
// result reached it; a stream that joins a registered observer still needs it.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/transactions_stream_shared_test.dart

import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

const _branch = 'branch-1';
const _agent = 'agent-1';

/// Like Ditto: a new observer gets the query's current result once, soon
/// after it registers. [holdNextRead] makes the next transactions read take
/// its snapshot at once but answer only when released, as a read that is
/// still in flight while a write lands.
class _Store extends FakeDittoStore {
  Completer<void>? _hold;

  /// Holds the next `SELECT ... FROM transactions` until the returned
  /// completer completes.
  Completer<void> holdNextRead() => _hold = Completer<void>();

  @override
  Future<FakeDittoResult> execute(
    String sql, {
    Map<String, dynamic>? arguments,
  }) async {
    final hold = _hold;
    final isRead =
        sql.trim().toUpperCase().startsWith('SELECT') &&
        sql.contains('FROM transactions');
    if (hold == null || !isRead) {
      return super.execute(sql, arguments: arguments);
    }
    _hold = null;
    final snapshot = await super.execute(sql, arguments: arguments);
    await hold.future;
    return snapshot;
  }

  @override
  FakeDittoObserver registerObserver(
    String sql, {
    Map<String, dynamic>? arguments,
    required void Function(FakeDittoResult) onChange,
  }) {
    final observer = super.registerObserver(
      sql,
      arguments: arguments,
      onChange: onChange,
    );
    unawaited(
      Future(() async {
        final initial = await super.execute(sql, arguments: arguments);
        if (!observer.cancelled) onChange(initial);
      }),
    );
    return observer;
  }
}

class _Ditto {
  final store = _Store();
  final sync = FakeDittoSync();
}

/// Capella's real transactions stream, on the fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  final _Ditto fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  final Talker talker = Talker();
}

/// Just enough box for the stream's agent filter.
class _Box extends Mock implements LocalStorage {
  @override
  String? getUserId() => _agent;
}

Map<String, dynamic> _sale(String id) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'agentId': _agent,
  'status': COMPLETE,
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': 500,
  'cashReceived': 500,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

void main() {
  late _Ditto ditto;
  late _Capella capella;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_Box());
    ditto = _Ditto();
    capella = _Capella(ditto);
  });

  tearDown(() async {
    await sharedStoreObservers.clear();
    await getIt.reset();
  });

  // `includePending` keeps the query off the Ticket Review setting.
  Stream<List<ITransaction>> sales({bool errors = false}) =>
      capella.transactionsStream(
        branchId: _branch,
        rethrowErrors: errors,
        includePending: true,
        removeAdjustmentTransactions: false,
        skipOriginalTransactionCheck: true,
        includeZeroSubTotal: true,
      );

  /// Every emission's ids, collected while [stream] is listened to.
  ({List<List<String>> emitted, StreamSubscription<List<ITransaction>> sub})
  collect(Stream<List<ITransaction>> stream) {
    final emitted = <List<String>>[];
    final sub = stream.listen(
      (rows) => emitted.add([for (final t in rows) t.id]),
    );
    return (emitted: emitted, sub: sub);
  }

  test('the first stream emits once when the observer answers before '
      'its seed read', () async {
    ditto.store.seed('transactions', _sale('t1'));
    final seedRead = ditto.store.holdNextRead();

    final pos = collect(sales());
    await pumpEventQueue();
    expect(pos.emitted, [
      ['t1'],
    ], reason: 'the new observer delivered while the seed was still read');

    seedRead.complete();
    await pumpEventQueue();
    expect(pos.emitted, [
      ['t1'],
    ], reason: 'the seed would decode and emit the same rows again');

    await pos.sub.cancel();
  });

  test(
    'a seed read older than a write the observer delivered is dropped',
    () async {
      ditto.store.seed('transactions', _sale('t1'));

      // Registered first, so the next stream's seed is the only initial read
      // it gets: no extra emission from a new observer.
      final first = collect(sales());
      await pumpEventQueue();
      // Its seed may land before the new observer's own first result.
      expect(first.emitted.last, ['t1']);

      final seedRead = ditto.store.holdNextRead();
      final pos = collect(sales());
      await pumpEventQueue();
      expect(pos.emitted, isEmpty, reason: 'its seed read is still in flight');

      // A sale lands while the seed (which saw only t1) is in flight.
      await ditto.store.execute(
        'INSERT INTO transactions DOCUMENTS (:doc)',
        arguments: {'doc': _sale('t2')},
      );
      await pumpEventQueue();
      expect(pos.emitted.single, unorderedEquals(['t1', 't2']));

      seedRead.complete();
      await pumpEventQueue();
      expect(
        pos.emitted,
        hasLength(1),
        reason: 'the older seed snapshot must not replace the newer rows',
      );

      await first.sub.cancel();
      await pos.sub.cancel();
    },
  );

  test('a stream that joins a registered observer is seeded once', () async {
    ditto.store.seed('transactions', _sale('t1'));

    final first = collect(sales());
    await pumpEventQueue();
    // Its seed may land before the new observer's own first result.
    expect(first.emitted.last, ['t1']);
    expect(ditto.store.liveObserverCount, 1);

    // Back to POS: the old stream left, the new one joins the lingering
    // observer, which sends it no initial result.
    await first.sub.cancel();
    final back = collect(sales());
    await pumpEventQueue();
    expect(back.emitted, [
      ['t1'],
    ], reason: 'its own seed is the only way to the rows');
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'it joined the observer instead of registering again',
    );

    // Changes still arrive through the shared observer.
    await ditto.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc)',
      arguments: {'doc': _sale('t2')},
    );
    await pumpEventQueue();
    expect(back.emitted, hasLength(2));
    expect(back.emitted.last, unorderedEquals(['t1', 't2']));

    await back.sub.cancel();
  });

  test('a row that does not decode is left out, the rest still emit', () async {
    ditto.store
      ..seed('transactions', _sale('t1'))
      ..seed('transactions', {..._sale('bad'), 'reviewedBy': 42});

    final pos = collect(sales());
    await pumpEventQueue();
    expect(pos.emitted.last, ['t1']);

    await pos.sub.cancel();
  });

  group('a seed read that fails', () {
    setUp(() {
      ditto.store
        ..seed('transactions', _sale('t1'))
        ..failOn = 'FROM transactions'
        ..failOnTimes = 1;
    });

    test('answers an empty list by default, then the observer', () async {
      final pos = collect(sales());
      await pumpEventQueue();
      expect(pos.emitted, [
        <String>[],
        ['t1'],
      ]);

      await pos.sub.cancel();
    });

    test('is that error when the caller asks for errors', () async {
      final errors = <Object>[];
      final emitted = <List<String>>[];
      final sub = sales(errors: true).listen(
        (rows) => emitted.add([for (final t in rows) t.id]),
        onError: errors.add,
      );
      await pumpEventQueue();
      expect(errors.single, isA<StateError>());
      expect(emitted, [
        ['t1'],
      ]);

      await sub.cancel();
    });

    test('says nothing once the stream was cancelled', () async {
      final seedRead = ditto.store.holdNextRead();
      final pos = collect(sales());
      await pos.sub.cancel();
      seedRead.complete();
      await pumpEventQueue();
      expect(pos.emitted, isEmpty);
    });
  });

  group('a seed read that fails after the observer delivered', () {
    test('keeps the live rows instead of an empty list', () async {
      ditto.store.seed('transactions', _sale('t1'));
      final seedRead = ditto.store.holdNextRead();

      final pos = collect(sales());
      await pumpEventQueue();
      expect(pos.emitted, [
        ['t1'],
      ]);

      seedRead.completeError(StateError('store busy'));
      await pumpEventQueue();
      expect(pos.emitted, [
        ['t1'],
      ], reason: 'an empty list would make the transaction look gone');

      await pos.sub.cancel();
    });

    test('adds no error when the caller asks for errors', () async {
      ditto.store.seed('transactions', _sale('t1'));
      final seedRead = ditto.store.holdNextRead();

      final errors = <Object>[];
      final emitted = <List<String>>[];
      final sub = sales(errors: true).listen(
        (rows) => emitted.add([for (final t in rows) t.id]),
        onError: errors.add,
      );
      await pumpEventQueue();
      expect(emitted, [
        ['t1'],
      ]);

      seedRead.completeError(StateError('store busy'));
      await pumpEventQueue();
      expect(errors, isEmpty, reason: 'the stream already has live rows');
      expect(emitted, [
        ['t1'],
      ]);

      await sub.cancel();
    });
  });
}
