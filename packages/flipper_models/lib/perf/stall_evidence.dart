import 'dart:collection';

/// One frame the engine reported, kept for [FrameStats].
class _Frame {
  _Frame(this.arrivedAt, this.build, this.raster, this.total);

  final DateTime arrivedAt;
  final Duration build;
  final Duration raster;
  final Duration total;
}

/// The last frames' build and raster times.
///
/// A `ui_stall` event says the main isolate stopped for `lag_ms` but, when no
/// labelled op was running, not why. The frames around it tell the two big
/// causes apart: one frame whose **build** took seconds is widget work on the
/// UI thread; one whose **raster** took seconds is the GPU/driver; no frame at
/// all while the thread was blocked means it was stuck outside the frame
/// pipeline (a Ditto FFI call, a microtask, the garbage collector).
///
/// The engine delivers frame timings in batches, a moment after the frames
/// themselves, so [summary] is read a little after the stall ends.
class FrameStats {
  FrameStats({DateTime Function()? clock, this.capacity = 240})
    : _clock = clock ?? DateTime.now;

  static final FrameStats instance = FrameStats();

  final int capacity;
  final DateTime Function() _clock;
  final ListQueue<_Frame> _frames = ListQueue<_Frame>();

  /// Records one frame the engine finished.
  void record({
    required Duration build,
    required Duration raster,
    required Duration total,
  }) {
    _frames.addLast(_Frame(_clock(), build, raster, total));
    while (_frames.length > capacity) {
      _frames.removeFirst();
    }
  }

  /// The frames that arrived in the last [window], as one short line:
  /// `n=4 worst_build=8120ms worst_raster=14ms worst_total=8190ms`. `n=0` when
  /// none arrived (the thread was not producing frames).
  String summary(Duration window) {
    final since = _clock().subtract(window);
    var n = 0;
    var build = Duration.zero;
    var raster = Duration.zero;
    var total = Duration.zero;
    for (final f in _frames) {
      if (f.arrivedAt.isBefore(since)) continue;
      n++;
      if (f.build > build) build = f.build;
      if (f.raster > raster) raster = f.raster;
      if (f.total > total) total = f.total;
    }
    if (n == 0) return 'n=0';
    return 'n=$n worst_build=${build.inMilliseconds}ms '
        'worst_raster=${raster.inMilliseconds}ms '
        'worst_total=${total.inMilliseconds}ms';
  }
}

/// How busy Ditto's observers were lately: callbacks and registrations.
///
/// Observer callbacks over 250 ms are already named in the perf trail, but
/// many short ones add up, and none of them shows when the cost is spent
/// before Ditto hands the result to Dart. This keeps every callback, so a
/// stall report can say "14 callbacks, 1.8 s together, the busiest was
/// `transactionsStream`".
class ObserverLoad {
  ObserverLoad({DateTime Function()? clock, this.capacity = 400})
    : _clock = clock ?? DateTime.now;

  static final ObserverLoad instance = ObserverLoad();

  final int capacity;
  final DateTime Function() _clock;
  final ListQueue<({DateTime at, String name, int ms})> _calls =
      ListQueue<({DateTime at, String name, int ms})>();

  void record(String name, int ms) {
    _calls.addLast((at: _clock(), name: name, ms: ms));
    while (_calls.length > capacity) {
      _calls.removeFirst();
    }
  }

  /// `n=14 total=1830ms top=transactionsStream:620ms` for the last [window];
  /// `n=0` when no observer called back.
  String summary(Duration window) {
    final since = _clock().subtract(window);
    var n = 0;
    var total = 0;
    final byName = <String, int>{};
    for (final c in _calls) {
      if (c.at.isBefore(since)) continue;
      n++;
      total += c.ms;
      byName.update(c.name, (v) => v + c.ms, ifAbsent: () => c.ms);
    }
    if (n == 0) return 'n=0';
    final top = byName.entries.reduce((a, b) => b.value > a.value ? b : a);
    return 'n=$n total=${total}ms top=${top.key}:${top.value}ms';
  }
}
