import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flutter/foundation.dart';

/// One Ditto store observer per query, shared by every listener of it, and
/// kept for [linger] after the last listener leaves.
///
/// Registering an observer is a synchronous FFI call on the UI isolate, and
/// so is cancelling one. While Ditto is busy (a till syncing variants and
/// stock) a registration on `transactions` blocked the UI for 60 s or 120 s,
/// and Windows showed "Not Responding". Books opened four of them on every
/// open, again on every provider invalidation (its bootstrap invalidates the
/// streams up to four times), again on every return from the POS, and again
/// for each new period. Here a listener that comes back, or a second stream
/// over the same query, reuses the observer that is already registered.
class SharedChangeFeeds {
  SharedChangeFeeds({this.linger = defaultLinger});

  /// Long enough to outlive a provider invalidation (the old stream is
  /// cancelled and the new one listens in the same frame) and Books'
  /// delayed bootstrap refreshes.
  static const defaultLinger = Duration(seconds: 30);

  /// How long a feed nobody listens to stays registered.
  final Duration linger;

  /// Feeds per store (by identity), then per query and arguments.
  final Map<Object, Map<String, _Feed>> _feeds =
      Map<Object, Map<String, _Feed>>.identity();

  /// Observers registered now, idle ones included.
  @visibleForTesting
  int get registered =>
      _feeds.values.fold(0, (sum, byQuery) => sum + byQuery.length);

  /// Fires whenever the result of [query] on [store] may have changed. The
  /// rows are never read, so Ditto decodes nothing on this isolate.
  ///
  /// A failed registration is an error on the returned stream, which then
  /// sends nothing more; listening again tries again.
  Stream<void> watch({
    required Object store,
    required String collection,
    required String query,
    required Map<String, dynamic> arguments,
  }) {
    final key = feedKey(query, arguments);
    late final StreamController<void> listener;
    _Feed? attached;
    listener = StreamController<void>(
      onListen: () {
        try {
          attached = _attach(key, store, collection, query, arguments);
          attached!.listeners.add(listener);
        } catch (e) {
          debugPrint('watchChanges($collection): $e');
          listener.addError(e);
        }
      },
      onCancel: () {
        final feed = attached;
        attached = null;
        if (feed == null) return;
        feed.listeners.remove(listener);
        if (feed.listeners.isEmpty) _release(store, key, feed);
      },
    );
    return listener.stream;
  }

  _Feed _attach(
    String key,
    Object store,
    String collection,
    String query,
    Map<String, dynamic> arguments,
  ) {
    final existing = _feeds[store]?[key];
    if (existing != null) {
      existing.idle?.cancel();
      existing.idle = null;
      return existing;
    }
    final feed = _Feed();
    // Throws before anything is kept: a failed registration opened nothing.
    feed.observer = registerTrackedObserver(
      store: store,
      name: 'watchChanges',
      collection: collection,
      query: query,
      arguments: arguments,
      // A listener leaves this set when it cancels, so none here is closed.
      onChange: (_) {
        for (final l in List.of(feed.listeners)) {
          l.add(null);
        }
      },
    );
    _feeds.putIfAbsent(store, () => <String, _Feed>{})[key] = feed;
    return feed;
  }

  /// Cancels [feed]'s observer after [linger], unless a listener comes
  /// first ([_attach] stops the timer).
  void _release(Object store, String key, _Feed feed) {
    feed.idle = Timer(linger, () {
      final byQuery = _feeds[store]!..remove(key);
      if (byQuery.isEmpty) _feeds.remove(store);
      unawaited(feed.observer.cancel());
    });
  }

  /// Same query and arguments, in any key order: same feed.
  @visibleForTesting
  static String feedKey(String query, Map<String, dynamic> arguments) {
    final args = jsonEncode(
      SplayTreeMap<String, dynamic>.of(arguments),
      toEncodable: (v) => v.toString(),
    );
    return '$query|$args';
  }
}

class _Feed {
  late final TrackedDittoObserver observer;
  final Set<StreamController<void>> listeners = <StreamController<void>>{};
  Timer? idle;
}
