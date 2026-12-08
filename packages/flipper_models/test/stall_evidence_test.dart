import 'package:flipper_models/perf/stall_evidence.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  Duration ms(int v) => Duration(milliseconds: v);

  /// The range from [back] before now to [ahead] after it.
  ({DateTime from, DateTime to}) around(
    Duration back, [
    Duration ahead = Duration.zero,
  ]) => (from: now.subtract(back), to: now.add(ahead));

  setUp(() => now = DateTime.utc(2026, 12, 8, 9));

  group('FrameStats', () {
    String summary(FrameStats stats, ({DateTime from, DateTime to}) range) =>
        stats.summary(from: range.from, to: range.to);

    test('says n=0 when no frame arrived', () {
      final stats = FrameStats(clock: () => now);
      expect(summary(stats, around(const Duration(seconds: 10))), 'n=0');
    });

    test('names the worst build, raster and total in the range', () {
      final stats = FrameStats(clock: () => now);
      stats.record(build: ms(8000), raster: ms(5), total: ms(8010));
      now = now.add(const Duration(seconds: 1));
      stats.record(build: ms(4), raster: ms(900), total: ms(910));
      expect(
        summary(stats, around(const Duration(seconds: 5))),
        'n=2 worst_build=8000ms worst_raster=900ms worst_total=8010ms',
      );
    });

    test('leaves out frames before and after the range', () {
      final stats = FrameStats(clock: () => now);
      final start = now;
      stats.record(build: ms(8000), raster: ms(5), total: ms(8010));
      now = start.add(const Duration(seconds: 30));
      stats.record(build: ms(3), raster: ms(2), total: ms(6));
      now = start.add(const Duration(seconds: 60));
      stats.record(build: ms(7000), raster: ms(9), total: ms(7010));

      // Only the middle frame: one stall's range never takes in the next
      // stall's frames, however late the report is read.
      expect(
        stats.summary(
          from: start.add(const Duration(seconds: 25)),
          to: start.add(const Duration(seconds: 35)),
        ),
        'n=1 worst_build=3ms worst_raster=2ms worst_total=6ms',
      );
    });

    test('keeps only the newest frames', () {
      final stats = FrameStats(clock: () => now, capacity: 2);
      for (final b in [900, 5, 6]) {
        stats.record(build: ms(b), raster: ms(1), total: ms(b + 1));
      }
      // The 900 ms frame, the oldest, is the one dropped.
      expect(
        summary(stats, around(const Duration(seconds: 5))),
        'n=2 worst_build=6ms worst_raster=1ms worst_total=7ms',
      );
    });
  });

  test('the shared buffers hold a few seconds of frames and callbacks', () {
    // 240 frames is four seconds at 60 Hz: enough for the run-up, a stall
    // and the 1.5 s before its frames are read.
    expect(FrameStats.instance.capacity, 240);
    expect(ObserverLoad.instance.capacity, 400);
  });

  group('ObserverLoad', () {
    String summary(ObserverLoad load, ({DateTime from, DateTime to}) range) =>
        load.summary(from: range.from, to: range.to);

    test('says n=0 when nothing called back', () {
      expect(
        summary(
          ObserverLoad(clock: () => now),
          around(const Duration(seconds: 5)),
        ),
        'n=0',
      );
    });

    test('adds the callbacks up and names the busiest observer', () {
      final load = ObserverLoad(clock: () => now);
      load.record('transactionsStream', 600);
      load.record('openPosTicketsTransactionsStream', 120);
      load.record('transactionsStream', 20);
      expect(
        summary(load, around(const Duration(seconds: 5))),
        'n=3 total=740ms top=transactionsStream:620ms',
      );
    });

    test('leaves out callbacks before and after the range', () {
      final load = ObserverLoad(clock: () => now);
      final start = now;
      load.record('old', 900);
      now = start.add(const Duration(seconds: 30));
      load.record('new', 10);
      now = start.add(const Duration(seconds: 60));
      load.record('later', 700);
      expect(
        load.summary(
          from: start.add(const Duration(seconds: 25)),
          to: start.add(const Duration(seconds: 35)),
        ),
        'n=1 total=10ms top=new:10ms',
      );
    });

    test('keeps only the newest callbacks', () {
      final load = ObserverLoad(clock: () => now, capacity: 2);
      load.record('oldest', 900);
      load.record('a', 5);
      load.record('b', 6);
      expect(
        summary(load, around(const Duration(seconds: 5))),
        'n=2 total=11ms top=b:6ms',
      );
    });
  });
}
