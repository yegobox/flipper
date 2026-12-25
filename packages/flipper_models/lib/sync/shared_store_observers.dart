import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// One Ditto store observer per store, query and arguments, shared by every
/// caller that registers the same query, and kept for a while after the last
/// one cancels.
///
/// Registering an observer is a synchronous FFI call on the UI isolate
/// (`ditto_live_query_start`), and so is cancelling one. While Ditto is busy
/// (a till syncing variants and stock) one registration blocked Windows tills
/// for 60 s or 120 s. The POS cart's `pendingTransaction` observer was
/// registered again on every rebuild of its provider: about 40 call sites
/// invalidate it (every sale, ticket resume, customer change, user switch),
/// and some sessions paid that over 100 times.
///
/// Here a caller that comes back, or a second caller over the same query,
/// joins the observer that is already registered. Each caller keeps its own
/// callback, so per-caller state (a cart's last emitted row, a closed
/// controller) still decides what it does with a result.
///
/// A caller that joins an existing observer gets no initial result: Ditto
/// sends that only when an observer is registered. Callers seed themselves
/// with a `store.execute` of the same query, as the POS streams already do.
///
/// The same pattern for Books' change feeds is `SharedChangeFeeds`
/// (flipper_web, PR #1017).
class SharedStoreObservers {
  SharedStoreObservers({this.linger = defaultLinger});

  /// Long enough to outlive a provider invalidation (the old stream is
  /// cancelled and the new one registers a few awaits later) and a short
  /// visit to another screen.
  static const defaultLinger = Duration(seconds: 30);

  /// How long an observer nobody listens to stays registered, unless a
  /// caller asks for longer.
  final Duration linger;

  /// Observers per store (by identity), then per query and arguments.
  final Map<Object, Map<String, _SharedObserver>> _byStore =
      Map<Object, Map<String, _SharedObserver>>.identity();

  /// Observers registered with Ditto now, idle ones included.
  @visibleForTesting
  int get registered =>
      _byStore.values.fold(0, (sum, byQuery) => sum + byQuery.length);

  /// Callers attached to the observer for [query] and [arguments] on [store].
  @visibleForTesting
  int listenersOf(
    Object store,
    String query, [
    Map<String, dynamic>? arguments,
  ]) => _byStore[store]?[observerKey(query, arguments)]?.listeners.length ?? 0;

  /// Like [registerTrackedObserver], except that it registers with Ditto only
  /// when no observer for this query and these arguments is registered on
  /// this store. [onChange] gets every result from then on, until the
  /// returned handle is cancelled.
  ///
  /// [linger] keeps the observer registered that long after the last caller
  /// cancels; the longest any caller asked for wins. A registration that
  /// throws keeps nothing, and the next call tries again.
  SharedStoreObserver register<R>({
    dynamic ditto,
    dynamic store,
    required String name,
    required String collection,
    required String query,
    Map<String, dynamic>? arguments,
    Duration? linger,
    required void Function(R queryResult) onChange,
  }) {
    assert(ditto != null || store != null, 'pass ditto or store');
    final Object target = store ?? ditto.store;
    final key = observerKey(query, arguments);
    final byQuery = _byStore[target];
    var shared = byQuery?[key];
    final joined = shared != null;
    if (shared != null) {
      shared.idle?.cancel();
      shared.idle = null;
    } else {
      shared = _SharedObserver();
      final owner = shared;
      // Throws before anything is kept: a failed registration opened nothing.
      owner.observer = registerTrackedObserver(
        store: target,
        name: name,
        collection: collection,
        query: query,
        arguments: arguments,
        // Registered once and kept, so a kill during it is worth naming.
        critical: true,
        onChange: (dynamic queryResult) => owner.deliver(name, queryResult),
      );
      (byQuery ?? (_byStore[target] = <String, _SharedObserver>{}))[key] =
          owner;
    }
    final wanted = linger ?? this.linger;
    if (wanted > shared.linger) shared.linger = wanted;

    late final SharedStoreObserver handle;
    handle = SharedStoreObserver._(
      () {
        final owner = shared!;
        owner.listeners.remove(handle);
        if (owner.listeners.isEmpty) _release(target, key, owner);
      },
      (dynamic queryResult) => onChange(queryResult as R),
      joined: joined,
    );
    shared.listeners.add(handle);
    return handle;
  }

  /// Cancels [shared]'s Ditto observer after its linger, unless a caller
  /// registers the same query first ([register] stops the timer).
  void _release(Object store, String key, _SharedObserver shared) {
    shared.idle?.cancel();
    shared.idle = Timer(shared.linger, () {
      final byQuery = _byStore[store];
      if (byQuery != null && identical(byQuery[key], shared)) {
        byQuery.remove(key);
        if (byQuery.isEmpty) _byStore.remove(store);
      }
      unawaited(shared.observer.cancel());
    });
  }

  /// Cancels every observer now, so one test's observers never reach the next.
  @visibleForTesting
  Future<void> clear() async {
    final all = [for (final byQuery in _byStore.values) ...byQuery.values];
    _byStore.clear();
    for (final shared in all) {
      shared.idle?.cancel();
      shared.listeners.clear();
      await shared.observer.cancel();
    }
  }

  /// Same query and arguments, in any key order: same observer.
  @visibleForTesting
  static String observerKey(String query, Map<String, dynamic>? arguments) {
    final args = jsonEncode(
      SplayTreeMap<String, dynamic>.of(arguments ?? const <String, dynamic>{}),
      toEncodable: (v) => v.toString(),
    );
    return '$query|$args';
  }
}

/// The app's shared store observers.
final SharedStoreObservers sharedStoreObservers = SharedStoreObservers();

/// Sync subscriptions shared per Ditto, query and arguments by callers that
/// hold one and let it go, like [SharedStoreObservers] does for observers.
///
/// `SharedSyncSubscriptions` (supabase_models) keeps one subscription for the
/// whole session, which suits a branch-wide query. A query pinned to one cart
/// would leave a subscription behind for every ticket a till ever opened.
/// Registering and cancelling are synchronous FFI calls on the UI isolate,
/// and the cart's lines stream is rebuilt on every invalidation of the cart
/// providers (about 40 call sites). Here a rebuild takes the subscription that
/// is already registered, and the last holder's release cancels it only after
/// [linger], off the rebuild's path.
class SharedSyncSubscriptionLeases {
  SharedSyncSubscriptionLeases({this.linger = defaultLinger});

  static const defaultLinger = SharedStoreObservers.defaultLinger;

  /// How long a subscription nobody holds stays registered.
  final Duration linger;

  final Map<Object, Map<String, _SharedSubscription>> _byDitto =
      Map<Object, Map<String, _SharedSubscription>>.identity();

  /// Subscriptions registered with Ditto now, idle ones included.
  @visibleForTesting
  int get registered =>
      _byDitto.values.fold(0, (sum, byQuery) => sum + byQuery.length);

  /// Holds the sync subscription for [query] and [arguments] on [ditto],
  /// registering it only when none is. A registration that throws keeps
  /// nothing, and the next call tries again.
  SyncSubscriptionLease acquire(
    dynamic ditto,
    String query, {
    Map<String, dynamic>? arguments,
  }) {
    final Object target = ditto;
    final key = SharedStoreObservers.observerKey(query, arguments);
    var shared = _byDitto[target]?[key];
    if (shared != null) {
      shared.idle?.cancel();
      shared.idle = null;
    } else {
      final dynamic subscription = arguments == null
          ? ditto.sync.registerSubscription(query)
          : ditto.sync.registerSubscription(query, arguments: arguments);
      shared = _SharedSubscription(subscription);
      (_byDitto[target] ??= <String, _SharedSubscription>{})[key] = shared;
    }
    shared.holders++;
    final owner = shared;
    return SyncSubscriptionLease._(() {
      owner.holders--;
      if (owner.holders == 0) _release(target, key, owner);
    });
  }

  void _release(Object ditto, String key, _SharedSubscription shared) {
    shared.idle = Timer(linger, () {
      final byQuery = _byDitto[ditto];
      if (byQuery != null && identical(byQuery[key], shared)) {
        byQuery.remove(key);
        if (byQuery.isEmpty) _byDitto.remove(ditto);
      }
      shared.cancel();
    });
  }

  /// Cancels every subscription now, so one test's never reach the next.
  @visibleForTesting
  void clear() {
    final all = [for (final byQuery in _byDitto.values) ...byQuery.values];
    _byDitto.clear();
    for (final shared in all) {
      shared.idle?.cancel();
      shared.cancel();
    }
  }
}

/// The app's shared, held sync subscriptions.
final SharedSyncSubscriptionLeases sharedSyncSubscriptionLeases =
    SharedSyncSubscriptionLeases();

/// One caller's hold on a shared sync subscription. [release] is idempotent.
class SyncSubscriptionLease {
  SyncSubscriptionLease._(this._onRelease);

  final void Function() _onRelease;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _onRelease();
  }
}

class _SharedSubscription {
  _SharedSubscription(this.subscription);

  final dynamic subscription;
  int holders = 0;
  Timer? idle;

  void cancel() {
    try {
      subscription.cancel();
    } catch (_) {
      // Already gone with its Ditto session.
    }
  }
}

/// Waits until the screen that asked for a store observer has painted, so the
/// observer is registered after it.
///
/// Registering is a synchronous FFI call on the UI isolate, and the first one
/// after launch took 2 s to 11 s on Windows tills while Ditto was syncing
/// (`obs-open:transactionsStream`, `obs-open:transactionItems`). A shared
/// observer only spares the second registration. Seed the stream with an async
/// `store.execute`, `await afterFirstPaint()`, then register: the till shows
/// its rows first and any stall falls behind them instead of in front.
///
/// It lets the seeded rows reach their widgets, then waits for the end of the
/// next frame (`endOfFrame` schedules one if none is). A hidden or minimised
/// window produces no frame, so the wait gives up after [maxWait]: going live
/// must never hang on the window being visible. With no binding (a headless
/// isolate, a plain unit test) there is no frame to wait for.
Future<void> afterFirstPaint({
  Duration maxWait = const Duration(seconds: 2),
  @visibleForTesting SchedulerBinding? binding,
}) async {
  // The seed's `controller.add` reaches its listeners in a microtask; let it
  // mark their widgets dirty before asking for the frame that shows them.
  await Future<void>.delayed(Duration.zero);
  final scheduler = binding ?? _schedulerBindingOrNull();
  if (scheduler == null) return;
  await scheduler.endOfFrame.timeout(maxWait, onTimeout: () {});
}

SchedulerBinding? _schedulerBindingOrNull() {
  try {
    return SchedulerBinding.instance;
  } catch (_) {
    return null;
  }
}

/// One caller's place on a shared observer. [cancel] only detaches the
/// caller; the Ditto observer goes once nobody has listened for its linger.
class SharedStoreObserver {
  SharedStoreObserver._(this._detach, this._onChange, {required this.joined});

  /// True when this caller joined an observer that was already registered.
  /// Ditto sends a new observer the query's current result; a joiner gets
  /// nothing until the next change, so it reads the query itself.
  final bool joined;

  final void Function() _detach;
  final void Function(dynamic queryResult) _onChange;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    _detach();
  }
}

class _SharedObserver {
  late final TrackedDittoObserver observer;
  final Set<SharedStoreObserver> listeners = <SharedStoreObserver>{};
  Duration linger = Duration.zero;
  Timer? idle;

  /// Hands [queryResult] to every caller still attached. One caller that
  /// throws does not keep the result from the others.
  void deliver(String name, dynamic queryResult) {
    for (final listener in List.of(listeners)) {
      if (listener._cancelled) continue;
      try {
        listener._onChange(queryResult);
      } catch (e, s) {
        debugPrint('shared observer $name: a listener threw: $e\n$s');
      }
    }
  }
}
