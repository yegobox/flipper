import 'dart:async';

import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

/// Just enough of a Ditto store: it counts registrations (each one is the
/// synchronous FFI call that froze tills) and lets a test fire results.
class _Store {
  int registrations = 0;
  int cancellations = 0;
  bool failNext = false;
  final List<void Function(dynamic)> callbacks = [];

  _Observer registerObserver(
    String query, {
    Map<String, dynamic>? arguments,
    required void Function(dynamic) onChange,
  }) {
    if (failNext) {
      failNext = false;
      throw StateError('ditto busy');
    }
    registrations++;
    callbacks.add(onChange);
    return _Observer(() {
      cancellations++;
      callbacks.remove(onChange);
    });
  }

  void fire(dynamic result) {
    for (final cb in List.of(callbacks)) {
      cb(result);
    }
  }
}

class _Observer {
  _Observer(this._onCancel);
  final void Function() _onCancel;
  void cancel() => _onCancel();
}

class _Ditto {
  final store = _Store();
}

const _query = 'SELECT * FROM transactions WHERE branchId = :branchId';
const _short = Duration(milliseconds: 20);

void main() {
  late SharedStoreObservers observers;
  late _Store store;

  setUp(() {
    observers = SharedStoreObservers(linger: _short);
    store = _Store();
  });

  tearDown(() => observers.clear());

  SharedStoreObserver listen(
    List<Object?> into, {
    Map<String, dynamic> arguments = const {'branchId': 'b1'},
    Object? on,
    Duration? linger,
  }) => observers.register(
    store: on ?? store,
    name: 'pendingTransaction',
    collection: 'transactions',
    query: _query,
    arguments: arguments,
    linger: linger,
    onChange: (Object? result) => into.add(result),
  );

  test('a second caller of the same query registers nothing new', () {
    final a = <Object?>[];
    final b = <Object?>[];
    listen(a);
    listen(b);

    expect(store.registrations, 1);
    expect(observers.registered, 1);
    expect(observers.listenersOf(store, _query, {'branchId': 'b1'}), 2);

    store.fire('r1');
    expect(a, ['r1']);
    expect(b, ['r1']);
  });

  test('a caller knows whether it joined: only a new observer gets Ditto\'s '
      'first result', () async {
    final first = listen([]);
    final second = listen([]);
    expect(first.joined, isFalse);
    expect(second.joined, isTrue);

    // A lingering observer is joined too.
    await first.cancel();
    await second.cancel();
    expect(listen([]).joined, isTrue);
  });

  test('argument order does not matter; argument values do', () {
    expect(
      SharedStoreObservers.observerKey(_query, {'a': 1, 'b': 2}),
      SharedStoreObservers.observerKey(_query, {'b': 2, 'a': 1}),
    );
    expect(
      SharedStoreObservers.observerKey(_query, null),
      SharedStoreObservers.observerKey(_query, const {}),
    );

    listen([], arguments: {'branchId': 'b1'});
    listen([], arguments: {'branchId': 'b2'});
    expect(store.registrations, 2);
  });

  test('each store gets its own observer', () {
    final other = _Store();
    listen([]);
    listen([], on: other);

    expect(store.registrations, 1);
    expect(other.registrations, 1);
    expect(observers.registered, 2);
  });

  test('takes a Ditto handle as well as a store', () {
    final ditto = _Ditto();
    final got = <Object?>[];
    observers.register<Object?>(
      ditto: ditto,
      name: 'transactionItems',
      collection: 'transaction_items',
      query: _query,
      onChange: got.add,
    );
    ditto.store.fire('r');

    expect(ditto.store.registrations, 1);
    expect(got, ['r']);
  });

  test('a cancelled caller hears nothing more; the others still do', () async {
    final a = <Object?>[];
    final b = <Object?>[];
    final first = listen(a);
    listen(b);

    await first.cancel();
    await first.cancel(); // twice is harmless
    store.fire('r');

    expect(first.isCancelled, isTrue);
    expect(a, isEmpty);
    expect(b, ['r']);
    expect(store.cancellations, 0);
  });

  test('a provider rebuild rejoins the observer instead of '
      're-registering', () async {
    final old = listen([]);
    await old.cancel(); // the old stream goes first...
    final rebuilt = <Object?>[];
    listen(rebuilt); // ...and the rebuilt one comes a few awaits later

    await Future<void>.delayed(_short * 3);
    store.fire('r');

    expect(store.registrations, 1);
    expect(store.cancellations, 0, reason: 'the linger timer was stopped');
    expect(rebuilt, ['r']);
  });

  test('nobody listening for the linger cancels the observer, and the next '
      'caller registers again', () async {
    final only = listen([]);
    await only.cancel();

    expect(store.cancellations, 0, reason: 'still lingering');
    await Future<void>.delayed(_short * 3);
    expect(store.cancellations, 1);
    expect(observers.registered, 0);

    listen([]);
    expect(store.registrations, 2);
  });

  test('the longest linger any caller asked for wins', () async {
    final long = listen([], linger: const Duration(seconds: 5));
    final short = listen([]);
    await long.cancel();
    await short.cancel();

    await Future<void>.delayed(_short * 3);
    expect(store.cancellations, 0);
    expect(observers.registered, 1);
  });

  test('a registration that throws keeps nothing; the next call tries '
      'again', () {
    store.failNext = true;
    expect(() => listen([]), throwsStateError);
    expect(observers.registered, 0);

    listen([]);
    expect(store.registrations, 1);
    expect(observers.registered, 1);
  });

  test('a listener that throws does not keep the result from the '
      'others', () {
    final got = <Object?>[];
    observers.register<Object?>(
      store: store,
      name: 'pendingTransaction',
      collection: 'transactions',
      query: _query,
      onChange: (_) => throw StateError('boom'),
    );
    observers.register<Object?>(
      store: store,
      name: 'pendingTransaction',
      collection: 'transactions',
      query: _query,
      onChange: got.add,
    );

    store.fire('r');
    expect(got, ['r']);
  });

  test('clear cancels every observer, idle or not', () async {
    final idle = listen([], arguments: {'branchId': 'b1'});
    listen([], arguments: {'branchId': 'b2'});
    await idle.cancel();

    await observers.clear();
    expect(store.cancellations, 2);
    expect(observers.registered, 0);
  });

  test('observers it registers are tracked and counted', () async {
    final before = dittoObserverStats.liveFor('pendingTransaction');
    final a = listen([]);
    final b = listen([]);
    expect(dittoObserverStats.liveFor('pendingTransaction'), before + 1);

    await a.cancel();
    await b.cancel();
    await Future<void>.delayed(_short * 3);
    expect(dittoObserverStats.liveFor('pendingTransaction'), before);
  });

  test('the app-wide instance lingers for the default', () {
    expect(sharedStoreObservers.linger, SharedStoreObservers.defaultLinger);
  });

  group('afterFirstPaint', () {
    test('with no binding there is no frame to wait for', () async {
      var done = false;
      unawaited(afterFirstPaint().then((_) => done = true));
      await pumpEventQueue();
      expect(done, isTrue);
    });

    test('gives up when no frame comes (a hidden window)', () async {
      final noFrames = _NoFrames();
      final watch = Stopwatch()..start();
      await afterFirstPaint(maxWait: _short, binding: noFrames);
      expect(watch.elapsed, greaterThanOrEqualTo(_short));
      expect(noFrames.asked, 1);
    });
  });
}

/// A binding whose frame never comes, as a minimised till window.
class _NoFrames extends Fake implements SchedulerBinding {
  int asked = 0;

  @override
  Future<void> get endOfFrame {
    asked++;
    return Completer<void>().future;
  }
}
