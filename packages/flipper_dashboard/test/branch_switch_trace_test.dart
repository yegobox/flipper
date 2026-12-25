// A Windows till froze switching branches and was killed from Task Manager,
// which left no report: a freeze is reported only once the screen moves
// again. A switch now runs as the critical op `branch_switch` (a kill during
// it is reported on the next start), and its one-at-a-time guard lives in
// memory, so a kill can no longer leave it stuck.
//
// Run from `flipper/packages/flipper_dashboard`:
//   flutter test test/branch_switch_trace_test.dart

import 'dart:async';

import 'package:flipper_dashboard/utils/branch_switch_trace.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> started;
  late List<String> finished;

  setUp(() {
    started = [];
    finished = [];
    PerfTrack.track = <T>(String label, Future<T> Function() body) async {
      started.add(label);
      try {
        return await body();
      } finally {
        finished.add(label);
      }
    };
  });

  tearDown(() {
    PerfTrack.track = PerfTrack.untracked;
    BranchSwitchTrace.resetForTest();
  });

  test('one switch at a time, and the next may start once it ends', () async {
    final first = BranchSwitchTrace.begin(untilPainted: () async {});
    expect(first, isNotNull);
    expect(BranchSwitchTrace.isRunning, isTrue);
    expect(BranchSwitchTrace.begin(untilPainted: () async {}), isNull);

    await first!.end();
    expect(BranchSwitchTrace.isRunning, isFalse);

    final second = BranchSwitchTrace.begin(untilPainted: () async {});
    expect(second, isNotNull);
    await second!.end();
  });

  test('the op stays open until the new branch has painted', () async {
    final painted = Completer<void>();
    final trace = BranchSwitchTrace.begin(untilPainted: () => painted.future)!;
    expect(started, ['branch_switch']);

    final ending = trace.end();
    await Future<void>.delayed(Duration.zero);
    expect(
      BranchSwitchTrace.isRunning,
      isFalse,
      reason: 'the next switch must not wait for the paint',
    );
    expect(finished, isEmpty, reason: 'the rebuild is still part of it');

    painted.complete();
    await ending;
    expect(finished, ['branch_switch']);
  });

  test('a failed paint wait still ends the op', () async {
    final trace = BranchSwitchTrace.begin(
      untilPainted: () async => throw StateError('no frame'),
    )!;

    await trace.end();
    expect(finished, ['branch_switch']);
  });

  test('ending twice is harmless', () async {
    final trace = BranchSwitchTrace.begin(untilPainted: () async {})!;
    await Future.wait([trace.end(), trace.end()]);
    await trace.end();
    expect(finished, ['branch_switch']);
  });

  testWidgets('waits for the next frame by default', (tester) async {
    final trace = BranchSwitchTrace.begin()!;
    var ended = false;
    unawaited(trace.end().then((_) => ended = true));

    await tester.pump();
    await tester.idle();
    expect(ended, isTrue);
    expect(finished, ['branch_switch']);
  });
}
