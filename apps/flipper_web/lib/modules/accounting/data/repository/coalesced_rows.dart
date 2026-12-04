import 'dart:async';

import 'package:flipper_models/perf/perf_track.dart';
import 'package:flutter/foundation.dart';

/// Rows that are read again at most once per [coalesce] after [changes] says
/// they may have changed.
///
/// Books used to watch transactions with an observer that decoded every
/// matching row on the UI isolate for each change. A till completes sales
/// all day, and Books' aging reads every finalized sale in the branch, so the
/// whole history was decoded on each sale. That stalled Books while people
/// recorded entries. Here a change only starts a timer, and a burst of them
/// costs one read.
///
/// A change feed that fails (its observer could not be registered, so it
/// sends nothing more) is subscribed to again after [retryBase], doubling up
/// to [retryMax] while it keeps failing, and each new subscription is
/// followed by one read for what the outage hid.
///
/// A paused listener stops the reads but keeps the change feed. Books'
/// stream providers are not auto-dispose, so when the cashier leaves Books
/// for the POS Riverpod only pauses them: reading the branch's sales after
/// every sale off-screen stalled the till, and the paused stream buffered
/// each result. The feed only notes that something changed meanwhile, and
/// resuming reads once if it did. The feed stays because registering a Ditto
/// observer is a synchronous call on the UI thread that blocked for a minute
/// or more on a busy till, every time the cashier came back to Books.
Stream<List<Map<String, dynamic>>> coalescedRows({
  required Future<List<Map<String, dynamic>>> Function() read,
  required Stream<void> Function() changes,
  required String perfLabel,
  Duration coalesce = const Duration(milliseconds: 250),
  Duration retryBase = const Duration(seconds: 1),
  Duration retryMax = const Duration(seconds: 30),
}) {
  StreamSubscription<void>? feed;
  Timer? feedRetry;
  var retryDelay = retryBase;
  Timer? timer;
  var loading = false;
  var dirty = false;
  var closed = false;
  var paused = false;
  // The rows last sent are out of date: something changed, or a read was
  // dropped, while paused, or the last read failed.
  var stale = false;
  late final StreamController<List<Map<String, dynamic>>> out;

  bool idle() => closed || paused;

  Future<void> load() async {
    if (idle()) return;
    loading = true;
    dirty = false;
    try {
      final rows = await PerfTrack.track(perfLabel, read);
      // Rows read for a listener that paused meanwhile are dropped, not
      // buffered: resuming reads again.
      if (!idle()) {
        out.add(rows);
        stale = false;
      } else {
        stale = true;
      }
    } catch (e, st) {
      debugPrint('[$perfLabel] read failed: $e');
      // Failed until a read succeeds: resuming tries again even if nothing
      // changes meanwhile.
      stale = true;
      if (!idle()) out.addError(e, st);
    } finally {
      loading = false;
      if (dirty && !idle()) {
        timer ??= Timer(coalesce, () {
          timer = null;
          unawaited(load());
        });
      }
    }
  }

  void schedule() {
    if (closed) return;
    if (paused) {
      stale = true;
      return;
    }
    if (loading) {
      dirty = true;
      return;
    }
    // Never pushed back by later changes, so a steady stream of sales
    // cannot starve the read.
    timer ??= Timer(coalesce, () {
      timer = null;
      unawaited(load());
    });
  }

  void subscribe() {
    feed = changes().listen(
      (_) {
        // The feed works again: the next failure starts from the base.
        retryDelay = retryBase;
        schedule();
      },
      onError: (Object e) {
        debugPrint('[$perfLabel] change feed: $e');
        if (closed || feedRetry != null) return;
        final dead = feed;
        feed = null;
        unawaited(dead?.cancel());
        // Paused: resuming subscribes again.
        if (paused) return;
        final delay = retryDelay;
        final doubled = retryDelay * 2;
        retryDelay = doubled > retryMax ? retryMax : doubled;
        feedRetry = Timer(delay, () {
          feedRetry = null;
          if (idle()) return;
          subscribe();
          schedule();
        });
      },
    );
  }

  /// Cancels every pending read or retry.
  void cancelTimers() {
    feedRetry?.cancel();
    feedRetry = null;
    // A read was due, or a change came during the read in flight (which
    // may predate it): it runs on resume instead.
    if (timer != null || dirty) stale = true;
    timer?.cancel();
    timer = null;
    dirty = false;
  }

  out = StreamController<List<Map<String, dynamic>>>(
    onListen: () {
      subscribe();
      unawaited(load());
    },
    onPause: () {
      paused = true;
      // A read in flight carries on: it is kept if the listener is back by
      // the time it ends, and dropped (marking the rows stale) if not.
      cancelTimers();
    },
    onResume: () {
      if (closed || !paused) return;
      paused = false;
      retryDelay = retryBase;
      if (feed == null) {
        // The feed failed while paused (or was retrying): what it hid is
        // read below.
        subscribe();
        stale = true;
      }
      if (!stale) return;
      stale = false;
      if (loading) {
        // A read still in flight may predate the change: one more follows.
        dirty = true;
      } else {
        unawaited(load());
      }
    },
    onCancel: () async {
      closed = true;
      cancelTimers();
      final current = feed;
      feed = null;
      await current?.cancel();
    },
  );
  return out.stream;
}
