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
/// causes apart: a frame whose **build** took most of `lag_ms` is widget work
/// on the UI thread; one whose **raster** did is the GPU/driver. When the
/// worst frame is far shorter than the stall, the thread was stuck outside the
/// frame pipeline (a Ditto FFI call, a microtask, the garbage collector).
///
/// The engine delivers frame timings in batches, a moment after the frames
/// themselves, so each frame is stamped when its timings arrive and a stall's
/// range has to reach a little past its end.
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

  /// The frames whose timings arrived between [from] and [to], as one short
  /// line: `n=4 worst_build=8120ms worst_raster=14ms worst_total=8190ms`.
  ///
  /// `n` counts every frame in the range, including the repaints right after
  /// a stall, so `n>0` is normal. Read `worst_total` against `lag_ms`: close
  /// to it, a frame was the stall; far below it, the stall was outside the
  /// frame pipeline. `n=0` only says no timings arrived in the range.
  String summary({required DateTime from, required DateTime to}) {
    var n = 0;
    var build = Duration.zero;
    var raster = Duration.zero;
    var total = Duration.zero;
    for (final f in _frames) {
      if (f.arrivedAt.isBefore(from) || f.arrivedAt.isAfter(to)) continue;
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

  /// Records one callback of observer [name] that took [ms], stamped when it
  /// ended.
  void record(String name, int ms) {
    _calls.addLast((at: _clock(), name: name, ms: ms));
    while (_calls.length > capacity) {
      _calls.removeFirst();
    }
  }

  /// `n=14 total=1830ms top=transactionsStream:620ms` for the callbacks that
  /// ended between [from] and [to]; `n=0` when no observer called back.
  String summary({required DateTime from, required DateTime to}) {
    var n = 0;
    var total = 0;
    final byName = <String, int>{};
    for (final c in _calls) {
      if (c.at.isBefore(from) || c.at.isAfter(to)) continue;
      n++;
      total += c.ms;
      byName.update(c.name, (v) => v + c.ms, ifAbsent: () => c.ms);
    }
    if (n == 0) return 'n=0';
    final top = byName.entries.reduce((a, b) => b.value > a.value ? b : a);
    return 'n=$n total=${total}ms top=${top.key}:${top.value}ms';
  }
}
