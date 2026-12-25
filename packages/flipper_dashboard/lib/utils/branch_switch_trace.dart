import 'dart:async';

import 'package:flipper_models/perf/perf_track.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/scheduler.dart';

/// One branch switch at a time, named in the perf trail while it runs.
///
/// A Windows till froze switching branches and was killed from Task Manager.
/// A freeze is only reported once the screen moves again, so that one left
/// nothing behind. While a switch runs it is a critical op (`branch_switch`):
/// a kill during it leaves the trail's marker, and the next start reports
/// `ui_hang_killed` with that label. The op lasts until the first frame after
/// the switch, because invalidating the branch providers rebuilds the screen
/// and reopens its Ditto observers there.
///
/// The guard lives in memory. The flag the switch used to keep in the box
/// (`branch_switching`) survived a kill and refused every later switch until
/// the user logged out.
class BranchSwitchTrace {
  BranchSwitchTrace._(this._untilPainted);

  static BranchSwitchTrace? _current;

  final Future<void> Function() _untilPainted;
  final Completer<void> _done = Completer<void>();
  late final Future<void> _tracked;

  /// Whether a switch is running in this process.
  static bool get isRunning => _current != null;

  /// Starts a switch, or returns null while another is still running.
  ///
  /// [untilPainted] replaces the wait for the next frame in tests.
  static BranchSwitchTrace? begin({Future<void> Function()? untilPainted}) {
    if (_current != null) return null;
    final trace = BranchSwitchTrace._(untilPainted ?? _nextFrame);
    _current = trace;
    trace._tracked = PerfTrack.track<void>(
      'branch_switch',
      () => trace._done.future,
    );
    return trace;
  }

  /// Lets the next switch start at once, then keeps the op open until the
  /// screen has painted the new branch. Safe to call more than once.
  Future<void> end() async {
    if (identical(_current, this)) _current = null;
    if (_done.isCompleted) return;
    try {
      await _untilPainted();
    } catch (_) {
      // Diagnostics must never hold the switch open.
    }
    if (!_done.isCompleted) _done.complete();
    await _tracked;
  }

  /// Waits for the end of the next frame. A minimised window paints nothing,
  /// so it gives up after two seconds.
  static Future<void> _nextFrame() => SchedulerBinding.instance.endOfFrame
      .timeout(const Duration(seconds: 2), onTimeout: () {});

  /// Forgets a switch a test left running.
  @visibleForTesting
  static void resetForTest() => _current = null;
}
