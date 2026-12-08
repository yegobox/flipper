// The cart's lines stream: its rows come from a read first, and the sync
// subscription and the observer (blocking FFI calls on the UI isolate)
// register only once that read has settled and the screen has painted. A
// stream that joins a registered observer reads the rows a change moved while
// it waited, and a read never replaces newer rows the observer delivered.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/transaction_items_stream_first_paint_test.dart

import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_item_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:ditto_live/ditto_live.dart' show Ditto;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

const _branch = 'branch-1';
const _txn = 'txn-1';

/// Like Ditto: a new observer gets the query's current result once, soon
/// after it registers. [holdNextRead] makes a lines read take its snapshot at
/// once but answer only when released.
class _Store extends FakeDittoStore {
  Completer<void>? _hold;
  int _skip = 0;

  /// Makes the next observer registration throw, as Ditto busy or closing.
  bool failRegister = false;

  /// Holds a later `SELECT ... FROM transaction_items` (the next one, or the
  /// one after [skip] others) until the returned completer completes.
  Completer<void> holdNextRead({int skip = 0}) {
    _skip = skip;
    return _hold = Completer<void>();
  }

  @override
  Future<FakeDittoResult> execute(
    String sql, {
    Map<String, dynamic>? arguments,
  }) async {
    final hold = _hold;
    final isRead =
        sql.trim().toUpperCase().startsWith('SELECT') &&
        sql.contains('FROM transaction_items');
    if (hold == null || !isRead) {
      return super.execute(sql, arguments: arguments);
    }
    if (_skip > 0) {
      _skip--;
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
    if (failRegister) {
      failRegister = false;
      throw StateError('ditto busy');
    }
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

/// A sync whose next registration can throw, as Ditto busy or closing.
class _Sync extends FakeDittoSync {
  bool failNext = false;

  @override
  FakeDittoSubscription registerSubscription(
    String dql, {
    Map<String, dynamic>? arguments,
  }) {
    if (failNext) {
      failNext = false;
      throw StateError('ditto busy');
    }
    return super.registerSubscription(dql, arguments: arguments);
  }
}

class _Ditto {
  final store = _Store();
  final sync = _Sync();
}

/// Capella's real transaction items stream, on the fake Ditto.
class _Capella extends Mock with CapellaTransactionItemMixin {
  _Capella(this.fake);

  final _Ditto fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  final Talker talker = Talker();
}

/// No Ditto yet: the stream answers an empty cart.
class _NoDitto extends Mock implements DittoService {
  @override
  Ditto? get dittoInstance => null;
}

class _CapellaBeforeDitto extends Mock with CapellaTransactionItemMixin {
  @override
  final DittoService dittoService = _NoDitto();

  @override
  final Talker talker = Talker();
}

Map<String, dynamic> _line(String id, {num qty = 1}) => {
  '_id': id,
  'id': id,
  'transactionId': _txn,
  'branchId': _branch,
  'name': 'Item $id',
  'variantId': 'v-$id',
  'qty': qty,
  'price': 100,
  'active': true,
  'doneWithTransaction': false,
  'createdAt': '2026-12-03T08:00:00.000Z',
};

void main() {
  late _Ditto ditto;
  late _Capella capella;

  setUp(() {
    ditto = _Ditto();
    capella = _Capella(ditto);
  });

  tearDown(() async {
    sharedSyncSubscriptionLeases.clear();
    await sharedStoreObservers.clear();
  });

  // No flag filters: the fake store has no COALESCE.
  Stream<List<TransactionItem>> cart() =>
      capella.transactionItemsStreams(transactionId: _txn, branchId: _branch);

  /// Every emission as `id x qty`, and every error, collected while [stream]
  /// is listened to.
  ({
    List<List<String>> emitted,
    List<Object> errors,
    StreamSubscription<List<TransactionItem>> sub,
  })
  collect(Stream<List<TransactionItem>> stream) {
    final emitted = <List<String>>[];
    final errors = <Object>[];
    final sub = stream.listen(
      (rows) => emitted.add([for (final i in rows) '${i.id}x${i.qty}']),
      onError: errors.add,
    );
    return (emitted: emitted, errors: errors, sub: sub);
  }

  Future<void> addLine(String id) => ditto.store.execute(
    'INSERT INTO transaction_items DOCUMENTS (:doc)',
    arguments: {'doc': _line(id)},
  );

  test('before Ditto starts it answers an empty cart', () async {
    final lines = await _CapellaBeforeDitto()
        .transactionItemsStreams(transactionId: _txn, branchId: _branch)
        .first;
    expect(lines, isEmpty);
  });

  test('registers nothing until its first read has settled', () async {
    ditto.store.seed('transaction_items', _line('a'));
    final seedRead = ditto.store.holdNextRead();

    final pos = collect(cart());
    await pumpEventQueue();
    expect(pos.emitted, isEmpty, reason: 'the read is still in flight');
    expect(ditto.sync.live, isEmpty, reason: 'no subscription before rows');
    expect(ditto.store.liveObserverCount, 0, reason: 'no observer either');

    seedRead.complete();
    await pumpEventQueue();
    expect(pos.emitted.first, ['ax1']);
    expect(ditto.sync.live, hasLength(1));
    expect(ditto.store.liveObserverCount, 1);

    // Live from then on.
    await addLine('b');
    await pumpEventQueue();
    expect(pos.emitted.last, unorderedEquals(['ax1', 'bx1']));

    await pos.sub.cancel();
    expect(
      ditto.sync.live,
      hasLength(1),
      reason: 'the subscription lingers for the next rebuild',
    );
  });

  test('a failed first read still goes live', () async {
    ditto.store
      ..seed('transaction_items', _line('a'))
      ..failOn = 'FROM transaction_items'
      ..failOnTimes = 1;

    final pos = collect(cart());
    await pumpEventQueue();
    expect(ditto.store.liveObserverCount, 1);
    expect(pos.emitted.last, ['ax1'], reason: "the observer's first result");

    await addLine('b');
    await pumpEventQueue();
    expect(pos.emitted.last, unorderedEquals(['ax1', 'bx1']));

    await pos.sub.cancel();
  });

  test('a stream cancelled before the paint registers nothing', () async {
    ditto.store.seed('transaction_items', _line('a'));
    final seedRead = ditto.store.holdNextRead();

    final pos = collect(cart());
    await pumpEventQueue();
    await pos.sub.cancel();
    seedRead.complete();
    await pumpEventQueue();

    expect(pos.emitted, isEmpty);
    expect(ditto.sync.live, isEmpty);
    expect(ditto.store.liveObserverCount, 0);
  });

  test('a failed sync subscription still registers the observer', () async {
    ditto.store.seed('transaction_items', _line('a'));
    ditto.sync.failNext = true;

    final pos = collect(cart());
    await pumpEventQueue();
    expect(ditto.sync.live, isEmpty);
    expect(ditto.store.liveObserverCount, 1);
    expect(pos.errors, isEmpty);

    // A tap's write reaches the cart: no stale line for a second tap.
    await addLine('b');
    await pumpEventQueue();
    expect(pos.emitted.last, unorderedEquals(['ax1', 'bx1']));

    await pos.sub.cancel();
  });

  test('a failed observer keeps the rows it read, with no error', () async {
    ditto.store
      ..seed('transaction_items', _line('a'))
      ..failRegister = true;

    final pos = collect(cart());
    await pumpEventQueue();
    expect(pos.emitted, [
      ['ax1'],
    ]);
    expect(pos.errors, isEmpty, reason: 'the cart already has its rows');
    expect(ditto.sync.live, hasLength(1), reason: 'sync still registers');

    await pos.sub.cancel();
  });

  test('a failed read and a failed observer end in one error', () async {
    ditto.store
      ..seed('transaction_items', _line('a'))
      ..failOn = 'FROM transaction_items'
      ..failOnTimes = 1
      ..failRegister = true;

    final pos = collect(cart());
    await pumpEventQueue();
    expect(pos.emitted, isEmpty);
    expect(
      pos.errors.single,
      isA<StateError>(),
      reason: 'the cart shows an error instead of loading forever',
    );

    await pos.sub.cancel();
  });

  group('the sync subscription', () {
    test('two streams of one cart share it', () async {
      ditto.store.seed('transaction_items', _line('a'));

      final a = collect(cart());
      final b = collect(cart());
      await pumpEventQueue();
      expect(ditto.sync.registered, hasLength(1));
      expect(ditto.sync.live, hasLength(1));

      // One leaving does not cancel it under the other.
      await a.sub.cancel();
      expect(ditto.sync.live, hasLength(1));
      await addLine('b');
      await pumpEventQueue();
      expect(b.emitted.last, unorderedEquals(['ax1', 'bx1']));

      await b.sub.cancel();
    });

    test(
      'a rebuilt cart stream takes it again instead of registering',
      () async {
        ditto.store.seed('transaction_items', _line('a'));

        final first = collect(cart());
        await pumpEventQueue();
        await first.sub.cancel();
        final rebuilt = collect(cart());
        await pumpEventQueue();

        expect(ditto.sync.registered, hasLength(1));
        expect(ditto.sync.live, hasLength(1));

        await rebuilt.sub.cancel();
      },
    );
  });

  test(
    'a line that does not decode is left out, the rest still emit',
    () async {
      ditto.store
        ..seed('transaction_items', _line('a'))
        ..seed('transaction_items', {..._line('bad'), 'lastTouched': 42});

      final pos = collect(cart());
      await pumpEventQueue();
      expect(pos.emitted.last, ['ax1']);

      await pos.sub.cancel();
    },
  );

  group('a rebuilt cart stream that joins the registered observer', () {
    test('ends in one error when both its reads fail', () async {
      ditto.store.seed('transaction_items', _line('a'));
      final first = collect(cart());
      await pumpEventQueue();
      await first.sub.cancel();

      ditto.store
        ..failOn = 'FROM transaction_items'
        ..failOnTimes = 2;
      final rebuilt = collect(cart());
      await pumpEventQueue();
      expect(rebuilt.emitted, isEmpty);
      expect(rebuilt.errors.single, isA<StateError>());

      await rebuilt.sub.cancel();
    });

    test('keeps its first rows when only the second read fails', () async {
      ditto.store.seed('transaction_items', _line('a'));
      final first = collect(cart());
      await pumpEventQueue();
      await first.sub.cancel();

      final seedRead = ditto.store.holdNextRead();
      final rebuilt = collect(cart());
      await pumpEventQueue();
      ditto.store
        ..failOn = 'FROM transaction_items'
        ..failOnTimes = 1;
      seedRead.complete();
      await pumpEventQueue();
      expect(rebuilt.emitted, [
        ['ax1'],
      ]);
      expect(rebuilt.errors, isEmpty);

      await rebuilt.sub.cancel();
    });

    test('gets a qty change made while it waited to register', () async {
      ditto.store.seed('transaction_items', _line('a'));

      final first = collect(cart());
      await pumpEventQueue();
      await first.sub.cancel();

      // Its first read sees qty 1; the qty becomes 2 before it joins, and
      // the lingering observer has nobody to give that to.
      final seedRead = ditto.store.holdNextRead();
      final rebuilt = collect(cart());
      await pumpEventQueue();
      await ditto.store.execute(
        'UPDATE transaction_items SET qty = :qty WHERE _id = :id',
        arguments: {'qty': 2, 'id': 'a'},
      );
      await pumpEventQueue();
      expect(rebuilt.emitted, isEmpty);

      seedRead.complete();
      await pumpEventQueue();
      expect(rebuilt.emitted.first, ['ax1']);
      expect(rebuilt.emitted.last, [
        'ax2',
      ], reason: 'without the second read the cart stays at qty 1');
      expect(ditto.store.liveObserverCount, 1, reason: 'it joined');

      await rebuilt.sub.cancel();
    });

    test(
      'drops a second read older than a change the observer delivered',
      () async {
        ditto.store.seed('transaction_items', _line('a'));

        final first = collect(cart());
        await pumpEventQueue();

        // Hold its second read (after joining), which sees only line a.
        final secondRead = ditto.store.holdNextRead(skip: 1);
        final rebuilt = collect(cart());
        await pumpEventQueue();
        expect(rebuilt.emitted, [
          ['ax1'],
        ]);

        await addLine('b');
        await pumpEventQueue();
        expect(rebuilt.emitted.last, unorderedEquals(['ax1', 'bx1']));

        secondRead.complete();
        await pumpEventQueue();
        expect(
          rebuilt.emitted,
          hasLength(2),
          reason: 'the older read must not drop line b again',
        );

        await first.sub.cancel();
        await rebuilt.sub.cancel();
      },
    );
  });
}
