import 'package:flipper_models/perf/stall_evidence.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  Duration ms(int v) => Duration(milliseconds: v);

  setUp(() => now = DateTime.utc(2026, 12, 8, 9));

  group('FrameStats', () {
    test('says n=0 when no frame arrived', () {
      final stats = FrameStats(clock: () => now);
      expect(stats.summary(const Duration(seconds: 10)), 'n=0');
    });

    test('names the worst build, raster and total in the window', () {
      final stats = FrameStats(clock: () => now);
      stats.record(build: ms(8000), raster: ms(5), total: ms(8010));
      now = now.add(const Duration(seconds: 1));
      stats.record(build: ms(4), raster: ms(900), total: ms(910));
      expect(
        stats.summary(const Duration(seconds: 5)),
        'n=2 worst_build=8000ms worst_raster=900ms worst_total=8010ms',
      );
    });

    test('leaves out frames older than the window', () {
      final stats = FrameStats(clock: () => now);
      stats.record(build: ms(8000), raster: ms(5), total: ms(8010));
      now = now.add(const Duration(seconds: 30));
      stats.record(build: ms(3), raster: ms(2), total: ms(6));
      expect(
        stats.summary(const Duration(seconds: 5)),
        'n=1 worst_build=3ms worst_raster=2ms worst_total=6ms',
      );
    });

    test('keeps only the newest frames', () {
      final stats = FrameStats(clock: () => now, capacity: 2);
      for (final b in [900, 5, 6]) {
        stats.record(build: ms(b), raster: ms(1), total: ms(b + 1));
      }
      expect(
        stats.summary(const Duration(seconds: 5)).startsWith('n=2 '),
        isTrue,
      );
    });
  });

  group('ObserverLoad', () {
    test('says n=0 when nothing called back', () {
      expect(
        ObserverLoad(clock: () => now).summary(const Duration(seconds: 5)),
        'n=0',
      );
    });

    test('adds the callbacks up and names the busiest observer', () {
      final load = ObserverLoad(clock: () => now);
      load.record('transactionsStream', 600);
      load.record('openPosTicketsTransactionsStream', 120);
      load.record('transactionsStream', 20);
      expect(
        load.summary(const Duration(seconds: 5)),
        'n=3 total=740ms top=transactionsStream:620ms',
      );
    });

    test('leaves out callbacks older than the window', () {
      final load = ObserverLoad(clock: () => now);
      load.record('old', 900);
      now = now.add(const Duration(seconds: 30));
      load.record('new', 10);
      expect(
        load.summary(const Duration(seconds: 5)),
        'n=1 total=10ms top=new:10ms',
      );
    });
  });
}
