import 'dart:async';

import 'package:flipper_web/services/ditto_mixins/shared_change_feeds.dart';
import 'package:flutter_test/flutter_test.dart';

// Ditto's Store is a final class; the feeds take it as `Object`.

class _Observer {
  var cancelled = false;
  void cancel() => cancelled = true;
}

class _Store {
  final registered = <(String, Map<String, dynamic>)>[];
  final observers = <_Observer>[];
  final onChanges = <void Function(dynamic)>[];
  Object? failWith;

  _Observer registerObserver(
    String query, {
    Map<String, dynamic> arguments = const {},
    void Function(dynamic)? onChange,
  }) {
    if (failWith != null) throw failWith!;
    registered.add((query, arguments));
    onChanges.add(onChange!);
    final observer = _Observer();
    observers.add(observer);
    return observer;
  }

  void change([int observer = 0]) => onChanges[observer](null);
}

const _query = 'SELECT * FROM transactions WHERE branchId = :branchId';

void main() {
  late _Store store;
  late SharedChangeFeeds feeds;

  setUp(() {
    store = _Store();
    feeds = SharedChangeFeeds(linger: const Duration(milliseconds: 50));
  });

  Stream<void> watch({
    Object? on,
    String query = _query,
    Map<String, dynamic> args = const {'branchId': 'b1'},
  }) => feeds.watch(
    store: on ?? store,
    collection: 'transactions',
    query: query,
    arguments: args,
  );

  test('registers nothing until listened to', () async {
    watch();
    await pumpEventQueue();
    expect(store.registered, isEmpty);
    expect(feeds.registered, 0);
  });

  test('streams over the same query share one observer', () async {
    var a = 0;
    var b = 0;
    final subA = watch().listen((_) => a++);
    // Same arguments in another order: still the same query.
    final subB = watch(
      args: {'branchId': 'b1', 'status': 'completed'},
    ).listen((_) {});
    final subC = feeds
        .watch(
          store: store,
          collection: 'transactions',
          query: _query,
          arguments: {'status': 'completed', 'branchId': 'b1'},
        )
        .listen((_) => b++);
    await pumpEventQueue();

    expect(store.registered, hasLength(2));
    expect(feeds.registered, 2);
    store.change(0);
    store.change(1);
    await pumpEventQueue();
    expect(a, 1);
    expect(b, 1);
    await subA.cancel();
    await subB.cancel();
    await subC.cancel();
  });

  test('a listener that comes back within the linger reuses the observer, '
      'so an invalidated provider does not register again', () async {
    var fired = 0;
    await watch().listen((_) {}).cancel();
    final again = watch().listen((_) => fired++);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(store.registered, hasLength(1));
    expect(store.observers.single.cancelled, isFalse);
    store.change();
    await pumpEventQueue();
    expect(fired, 1);
    await again.cancel();
  });

  test('the observer is cancelled once nobody has listened for the linger, '
      'and the next listener registers afresh', () async {
    final sub = watch().listen((_) {});
    await pumpEventQueue();
    await sub.cancel();
    expect(store.observers.single.cancelled, isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(store.observers.single.cancelled, isTrue);
    expect(feeds.registered, 0);

    final next = watch().listen((_) {});
    await pumpEventQueue();
    expect(store.registered, hasLength(2));
    expect(store.observers.last.cancelled, isFalse);
    await next.cancel();
  });

  test(
    'a cancelled listener hears nothing more while others still do',
    () async {
      var gone = 0;
      var kept = 0;
      final leaving = watch().listen((_) => gone++);
      final staying = watch().listen((_) => kept++);
      await pumpEventQueue();
      await leaving.cancel();

      store.change();
      await pumpEventQueue();
      expect(gone, 0);
      expect(kept, 1);
      await staying.cancel();
    },
  );

  test('each store has its own observers', () async {
    final other = _Store();
    final a = watch().listen((_) {});
    final b = watch(on: other).listen((_) {});
    await pumpEventQueue();

    expect(store.registered, hasLength(1));
    expect(other.registered, hasLength(1));
    await a.cancel();
    await b.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(feeds.registered, 0);
  });

  test('a failed registration is an error on the stream, keeps nothing, '
      'and the next listen tries again', () async {
    store.failWith = StateError('strict mode');
    final errors = <Object>[];
    final failed = watch().listen((_) {}, onError: errors.add);
    await pumpEventQueue();
    expect(errors, [isA<StateError>()]);
    expect(feeds.registered, 0);
    await failed.cancel();

    store.failWith = null;
    final next = watch().listen((_) {});
    await pumpEventQueue();
    expect(store.registered, hasLength(1));
    await next.cancel();
  });

  test('a listener that left before the change hears nothing', () async {
    // The controller of a cancelled listener is never added to.
    var fired = 0;
    final sub = watch().listen((_) => fired++);
    await pumpEventQueue();
    final onChange = store.onChanges.single;
    await sub.cancel();
    onChange(null);
    await pumpEventQueue();
    expect(fired, 0);
  });

  test('the default linger outlives Books\' bootstrap refreshes', () {
    expect(SharedChangeFeeds().linger, SharedChangeFeeds.defaultLinger);
    expect(SharedChangeFeeds.defaultLinger, const Duration(seconds: 30));
  });

  test('a key ignores argument order', () {
    expect(
      SharedChangeFeeds.feedKey(_query, {'a': 1, 'b': DateTime(2026)}),
      SharedChangeFeeds.feedKey(_query, {'b': DateTime(2026), 'a': 1}),
    );
    expect(
      SharedChangeFeeds.feedKey(_query, {'a': 1}),
      isNot(SharedChangeFeeds.feedKey(_query, {'a': 2})),
    );
  });
}
