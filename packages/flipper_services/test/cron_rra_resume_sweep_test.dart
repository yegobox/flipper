import 'dart:async';

import 'package:flipper_models/sync/utils/rra_resume_sweep.dart';
import 'package:flipper_services/cron_service.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test --no-pub test/cron_rra_resume_sweep_test.dart
//
// The periodic tasks start the RRA resume sweep, and dispose stops it.

class _FakeTimer implements Timer {
  _FakeTimer(this.duration);
  final Duration duration;
  bool cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled;
  @override
  int get tick => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(RraResumeSweepSchedule.reset);

  test('the periodic tasks start the RRA resume sweep once', () {
    final timers = <_FakeTimer>[];
    RraResumeSweepSchedule.waitFirstPaint = () => Completer<void>().future;
    RraResumeSweepSchedule.periodic = (d, _) {
      final t = _FakeTimer(d);
      timers.add(t);
      return t;
    };

    final cron = CronService()..debugSetupPeriodicTasks();
    expect(timers.single.duration, RraResumeSweepSchedule.interval);
    final again = CronService()..debugSetupPeriodicTasks();
    expect(timers, hasLength(1), reason: 'schedule() can run twice');

    cron.dispose();
    again.dispose();
    expect(timers.single.cancelled, isTrue);
  });

  test('a failed start still starts the RRA resume sweep', () async {
    final timers = <_FakeTimer>[];
    RraResumeSweepSchedule.waitFirstPaint = () => Completer<void>().future;
    RraResumeSweepSchedule.periodic = (d, _) {
      final t = _FakeTimer(d);
      timers.add(t);
      return t;
    };

    // No services are registered, so the first init step throws and
    // schedule() falls back to the essential services.
    final cron = CronService();
    await cron.schedule();
    expect(timers.single.duration, RraResumeSweepSchedule.interval);

    cron.dispose();
    expect(timers.single.cancelled, isTrue);
  });
}
