// The transactions stream on the shared observer: rows come from a read
// first, and the observer registers only after the screen has painted them.
// A read never replaces newer rows the observer delivered, a failed step
// never blanks rows that reached the stream, and a stream that joins a
// registered observer reads the rows a change moved while it waited.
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
/// after it registers. [holdNextRead] makes a transactions read take its
/// snapshot at once but answer only when released, as a read that is still in
/// flight while a write lands. [failRegister] makes the next registration
/// throw, as Ditto busy or closing.
class _Store extends FakeDittoStore {
  Completer<void>? _hold;
  int _skip = 0;
  bool failRegister = false;

  /// Holds a later `SELECT ... FROM transactions` (the next one, or the one
  /// after [skip] others) until the returned completer completes.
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
        sql.contains('FROM transactions');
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
  ({
    List<List<String>> emitted,
    List<Object> errors,
    StreamSubscription<List<ITransaction>> sub,
  })
  collect(Stream<List<ITransaction>> stream) {
    final emitted = <List<String>>[];
    final errors = <Object>[];
    final sub = stream.listen(
      (rows) => emitted.add([for (final t in rows) t.id]),
      onError: errors.add,
    );
    return (emitted: emitted, errors: errors, sub: sub);
  }

  Future<void> sell(String id) => ditto.store.execute(
    'INSERT INTO transactions DOCUMENTS (:doc)',
    arguments: {'doc': _sale(id)},
  );

  test('rows come from a read before the observer registers', () async {
    ditto.store.seed('transactions', _sale('t1'));
    final seedRead = ditto.store.holdNextRead();

    final pos = collect(sales());
    await pumpEventQueue();
    expect(pos.emitted, isEmpty, reason: 'the read is still in flight');
    expect(
      ditto.store.liveObserverCount,
      0,
      reason: 'the blocking registration waits for the rows to paint',
    );

    seedRead.complete();
    await pumpEventQueue();
    expect(ditto.store.liveObserverCount, 1);
    // The read, then the new observer's own first result. A new observer
    // needs no second read: Ditto's first result covers the wait.
    expect(pos.emitted, [
      ['t1'],
      ['t1'],
    ]);

    await sell('t2');
    await pumpEventQueue();
    expect(pos.emitted.last, unorderedEquals(['t1', 't2']));

    await pos.sub.cancel();
  });

  test('a stream cancelled before the paint registers nothing', () async {
    ditto.store.seed('transactions', _sale('t1'));
    final seedRead = ditto.store.holdNextRead();

    final pos = collect(sales());
    await pumpEventQueue();
    await pos.sub.cancel();
    seedRead.complete();
    await pumpEventQueue();

    expect(pos.emitted, isEmpty);
    expect(ditto.store.liveObserverCount, 0);
  });

  group('a stream that joins a registered observer', () {
    test('is seeded, and reads again once joined', () async {
      ditto.store.seed('transactions', _sale('t1'));

      final first = collect(sales());
      await pumpEventQueue();
      expect(first.emitted.last, ['t1']);
      expect(ditto.store.liveObserverCount, 1);

      // Back to POS: the old stream left, the new one joins the lingering
      // observer, which sends it no initial result.
      await first.sub.cancel();
      final back = collect(sales());
      await pumpEventQueue();
      expect(back.emitted, [
        ['t1'],
        ['t1'],
      ], reason: 'its own reads are the only way to the rows');
      expect(
        ditto.store.liveObserverCount,
        1,
        reason: 'it joined the observer instead of registering again',
      );

      // Changes still arrive through the shared observer.
      await sell('t2');
      await pumpEventQueue();
      expect(back.emitted, hasLength(3));
      expect(back.emitted.last, unorderedEquals(['t1', 't2']));

      await back.sub.cancel();
    });

    test('gets a sale that landed while it waited to register', () async {
      ditto.store.seed('transactions', _sale('t1'));

      final first = collect(sales());
      await pumpEventQueue();
      await first.sub.cancel();

      // Its first read saw only t1; t2 lands before it joins, and the
      // lingering observer has nobody to give it to.
      final seedRead = ditto.store.holdNextRead();
      final back = collect(sales());
      await pumpEventQueue();
      await sell('t2');
      await pumpEventQueue();
      expect(back.emitted, isEmpty);

      seedRead.complete();
      await pumpEventQueue();
      expect(back.emitted.first, ['t1']);
      expect(
        back.emitted.last,
        unorderedEquals(['t1', 't2']),
        reason:
            'without the second read t2 would stay hidden until the '
            'next change',
      );

      await back.sub.cancel();
    });

    test(
      'drops a second read older than a write the observer delivered',
      () async {
        ditto.store.seed('transactions', _sale('t1'));

        final first = collect(sales());
        await pumpEventQueue();

        // Hold its second read (after joining), which sees only t1.
        final secondRead = ditto.store.holdNextRead(skip: 1);
        final pos = collect(sales());
        await pumpEventQueue();
        expect(pos.emitted, [
          ['t1'],
        ]);

        // A sale lands while that read is in flight.
        await sell('t2');
        await pumpEventQueue();
        expect(pos.emitted.last, unorderedEquals(['t1', 't2']));

        secondRead.complete();
        await pumpEventQueue();
        expect(
          pos.emitted,
          hasLength(2),
          reason: 'the older read must not replace the newer rows',
        );
        expect(pos.emitted.last, unorderedEquals(['t1', 't2']));

        await first.sub.cancel();
        await pos.sub.cancel();
      },
    );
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

    test('still registers, so later sales arrive', () async {
      final pos = collect(sales());
      await pumpEventQueue();
      expect(ditto.store.liveObserverCount, 1);

      await sell('t2');
      await pumpEventQueue();
      expect(pos.emitted.last, unorderedEquals(['t1', 't2']));

      await pos.sub.cancel();
    });

    test('is that error when the caller asks for errors', () async {
      final pos = collect(sales(errors: true));
      await pumpEventQueue();
      expect(pos.errors.single, isA<StateError>());
      expect(pos.emitted, [
        ['t1'],
      ]);

      await pos.sub.cancel();
    });

    test('says nothing once the stream was cancelled', () async {
      final seedRead = ditto.store.holdNextRead();
      final pos = collect(sales());
      await pos.sub.cancel();
      seedRead.complete();
      await pumpEventQueue();
      expect(pos.emitted, isEmpty);
    });

    test('and then a failed registration answer only once', () async {
      ditto.store.failRegister = true;
      final pos = collect(sales());
      await pumpEventQueue();
      expect(pos.emitted, [<String>[]]);

      await pos.sub.cancel();
    });
  });

  group('a step that fails after rows reached the stream', () {
    test('a failed registration keeps the rows', () async {
      ditto.store
        ..seed('transactions', _sale('t1'))
        ..failRegister = true;

      final pos = collect(sales());
      await pumpEventQueue();
      expect(pos.emitted, [
        ['t1'],
      ], reason: 'an empty list would make the transaction look gone');

      await pos.sub.cancel();
    });

    test('adds no error when the caller asks for errors', () async {
      ditto.store
        ..seed('transactions', _sale('t1'))
        ..failRegister = true;

      final pos = collect(sales(errors: true));
      await pumpEventQueue();
      expect(pos.errors, isEmpty, reason: 'the stream already has rows');
      expect(pos.emitted, [
        ['t1'],
      ]);

      await pos.sub.cancel();
    });

    test('a failed second read keeps the rows', () async {
      ditto.store.seed('transactions', _sale('t1'));
      final first = collect(sales());
      await pumpEventQueue();

      final seedRead = ditto.store.holdNextRead();
      final pos = collect(sales(errors: true));
      await pumpEventQueue();
      // The joiner's second read fails.
      ditto.store
        ..failOn = 'FROM transactions'
        ..failOnTimes = 1;
      seedRead.complete();
      await pumpEventQueue();

      expect(pos.errors, isEmpty);
      expect(pos.emitted, [
        ['t1'],
      ]);

      await first.sub.cancel();
      await pos.sub.cancel();
    });
  });
}
