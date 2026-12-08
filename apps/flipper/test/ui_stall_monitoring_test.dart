import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flipper_models/perf/perf_track.dart';
import 'package:flipper_models/perf/stall_evidence.dart';
import 'package:flipper_models/perf/ui_stall_watchdog.dart';
import 'package:flipper_rw/ui_stall_monitoring.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A log whose writes finish only when the test says so.
class _HeldLog extends PerfLogFile {
  _HeldLog(super.file);

  final lines = <String>[];
  final written = Completer<void>();

  @override
  Future<void> append(String line) {
    lines.add(line);
    return written.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> sent;
  late List<Map<String, Object?>> sentProperties;

  Future<void> send(String event, Map<String, Object?> properties) async {
    sent.add(event);
    sentProperties.add(properties);
  }

  setUp(() {
    sent = [];
    sentProperties = [];
    LocalMode.debugReset();
  });

  tearDown(LocalMode.debugReset);

  test('nothing is sent while the local-mode marker cannot be read', () async {
    LocalMode.debugReadMarker =
        () async => throw const FileSystemException('store locked');

    await sendStallTelemetry('ui_stall', const {'lag_ms': 3000}, send: send);

    // isOn is still its default false here, which must not count as "off".
    expect(LocalMode.isOn, isFalse);
    expect(LocalMode.isLoaded, isFalse);
    expect(sent, isEmpty);
  });

  test('an unread marker is read first, then obeyed', () async {
    LocalMode.debugReadMarker = () async => {'businessId': 'b1'};
    await sendStallTelemetry('ui_stall', const {}, send: send);
    expect(LocalMode.isOn, isTrue);
    expect(sent, isEmpty);

    LocalMode.debugReset();
    LocalMode.debugReadMarker = () async => null;
    await sendStallTelemetry('ui_hang_killed', const {}, send: send);
    expect(sent, ['ui_hang_killed']);
  });

  test('a loaded mode decides without reading again', () async {
    var reads = 0;
    LocalMode.debugSet(true);
    LocalMode.debugReadMarker = () async {
      reads++;
      return null;
    };
    await sendStallTelemetry('ui_stall', const {}, send: send);
    expect(sent, isEmpty);

    LocalMode.debugSet(false);
    await sendStallTelemetry('ui_stall', const {'lag_ms': 3000}, send: send);
    expect(sent, ['ui_stall']);
    expect(sentProperties, [
      {'lag_ms': 3000},
    ]);
    expect(reads, 0);
  });

  test('a killed hang keeps its marker until the log line is written',
      () async {
    LocalMode.debugSet(false);
    final dir = Directory.systemTemp.createTempSync('ui_hang_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/inflight.json')
      ..writeAsStringSync(jsonEncode({'op': 'pos_search'}));
    final log = _HeldLog(File('${dir.path}/perf.log'));

    final reporting = reportKilledHang(marker, log, send: send);
    await Future<void>.delayed(Duration.zero);

    // Dying here must leave the marker for the next start to report.
    expect(log.lines.single, contains('ui_hang_killed {op: pos_search}'));
    expect(marker.existsSync(), isTrue);

    log.written.complete();
    await reporting;
    expect(marker.existsSync(), isFalse);
    expect(sent, ['ui_hang_killed']);
    expect(sentProperties, [
      {'op': 'pos_search'},
    ]);

    // Nothing left: the next start reports nothing.
    await reportKilledHang(marker, log, send: send);
    expect(log.lines, hasLength(1));
  });

  test('the ledger refresh is a critical op on the desktop trail', () async {
    addTearDown(() => PerfTrack.track = PerfTrack.untracked);
    final dir = Directory.systemTemp.createTempSync('ui_track_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/inflight.json');
    final trail = PerfOpTrail();
    installPerfTrackHook(trail);

    // Started before the marker is handed over, as at startup.
    final body = Completer<int>();
    final refresh = PerfTrack.track('books.ledger_refresh', () => body.future);
    trail.useMarkerFile(marker);

    expect(trail.running().single, startsWith('books.ledger_refresh'));
    // A kill now is reported on the next start.
    expect(
      PerfOpTrail.readLeftoverMarker(marker)?['op'],
      'books.ledger_refresh',
    );

    body.complete(7);
    expect(await refresh, 7);
    expect(marker.existsSync(), isFalse);
    expect(trail.recent().single, startsWith('books.ledger_refresh'));
  });

  test('a failing sender never escapes', () async {
    LocalMode.debugSet(false);
    await sendStallTelemetry(
      'ui_stall',
      const {},
      send: (_, __) async => throw StateError('analytics not ready'),
    );
  });

  group('stall evidence', () {
    final end = DateTime.utc(2026, 12, 8, 9);
    const stall = UiStall(
      lag: Duration(seconds: 3),
      running: ['pos_search(running 3000ms)'],
      recent: [],
    );

    test('the engine\'s frame timings reach the frame stats', () {
      final before = DateTime.now();
      recordFrameTimings([
        FrameTiming(
          vsyncStart: 0,
          buildStart: 0,
          buildFinish: 8000000,
          rasterStart: 8000000,
          rasterFinish: 8014000,
          rasterFinishWallTime: 8014000,
        ),
      ]);
      expect(
        FrameStats.instance.summary(from: before, to: DateTime.now()),
        'n=1 worst_build=8000ms worst_raster=14ms worst_total=8014ms',
      );
    });

    test('the stall event holds the observers of the stall only', () {
      var now = end.subtract(const Duration(seconds: 10));
      final load = ObserverLoad(clock: () => now);
      load.record('beforeRunUp', 900);
      now = end.subtract(const Duration(seconds: 1));
      load.record('blocked', 2800);
      now = end.add(const Duration(milliseconds: 500));
      load.record('afterwards', 700);

      expect(stallProperties(stall, end: end, observers: load, rssMb: 640), {
        'lag_ms': 3000,
        'running': 'pos_search(running 3000ms)',
        'recent': '',
        'stall_id': '2026-12-08T09:00:00.000Z',
        'observers_load': 'n=1 total=2800ms top=blocked:2800ms',
        'rss_mb': 640,
      });
      expect(
        stallProperties(stall, end: end, observers: load),
        isNot(contains('rss_mb')),
      );
    });

    test('the stall is reported at once; its frames follow, by stall id', () {
      final trail = PerfOpTrail();
      final events = <String>[];
      final properties = <Map<String, Object?>>[];
      trail.useReporter((event, p) {
        events.add(event);
        properties.add(p);
      });
      var now = end;
      final frames = FrameStats(clock: () => now);
      Duration? delay;
      void Function()? deferred;

      reportStall(
        trail,
        stall,
        end: end,
        frames: frames,
        observers: ObserverLoad(),
        rss: () => 512,
        later: (d, callback) {
          delay = d;
          deferred = callback;
          return Timer(Duration.zero, () {})..cancel();
        },
      );

      // Nothing waits for the frames: a kill now still leaves the stall.
      expect(events, ['ui_stall']);
      expect(properties.single['rss_mb'], 512);
      expect(delay, kStallEvidenceDelay);

      now = end.subtract(const Duration(seconds: 10));
      frames.record(build: ms(50), raster: ms(1), total: ms(60));
      now = end.add(const Duration(milliseconds: 200));
      frames.record(build: ms(2900), raster: ms(4), total: ms(2950));
      // The next stall blocks the timer; its frame must not count here.
      now = end.add(const Duration(seconds: 8));
      frames.record(build: ms(7000), raster: ms(9), total: ms(7020));
      deferred!();

      expect(events, ['ui_stall', 'ui_stall_frames']);
      expect(properties.last, {
        'stall_id': properties.first['stall_id'],
        'lag_ms': 3000,
        'frames': 'n=1 worst_build=2900ms worst_raster=4ms worst_total=2950ms',
      });
    });

    test('memory is in MB, and a failed read is left out', () {
      expect(rssMegabytes(() => 300 * 1024 * 1024), 300);
      expect(rssMegabytes(() => throw const OSError('no access')), isNull);
      expect(rssMegabytes(), greaterThan(0));
    });

    test(
      'a stall the watchdog sees is in perf.log before its frames',
      () async {
        LocalMode.debugSet(true);
        final dir = Directory.systemTemp.createTempSync('ui_monitor_');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('plugins.flutter.io/path_provider');
        messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          stopUiStallMonitoring();
          PerfOpTrail.instance
            ..useReporter(null)
            ..useMarkerFile(null);
          PerfTrack.track = PerfTrack.untracked;
          dir.deleteSync(recursive: true);
        });

        await startUiStallMonitoring();
        final watchdog = uiStallWatchdog;
        expect(watchdog, isNotNull);
        // A second start keeps the one watchdog.
        await startUiStallMonitoring();
        expect(uiStallWatchdog, same(watchdog));

        watchdog!.onStall(stall);
        final log = File('${dir.path}/perf/perf.log');
        bool written() => log.existsSync() && log.readAsStringSync().isNotEmpty;
        for (var i = 0; i < 100 && !written(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final lines = log.readAsLinesSync();
        expect(lines.single, contains('ui_stall {lag_ms: 3000'));
        expect(lines.single, contains('stall_id: '));

        stopUiStallMonitoring();
        expect(uiStallWatchdog, isNull);
      },
    );
  });
}

Duration ms(int v) => Duration(milliseconds: v);
