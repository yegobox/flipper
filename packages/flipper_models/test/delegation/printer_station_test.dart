import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/delegation/printer_station_test.dart
void main() {
  final noon = DateTime.utc(2026, 12, 25, 12);
  PrinterStation station(
    DateTime at, {
    String? printer = 'POS-80',
    bool hasProblem = false,
  }) => PrinterStation(
    deviceId: 'd1',
    branchId: 'b1',
    printer: printer,
    hasProblem: hasProblem,
    at: at.toIso8601String(),
  );

  test('a computer heard from lately is ready, or lacks a printer', () {
    final tracker = StationTracker()..update([station(noon)], noon);
    expect(tracker.healthOf('d1', noon), StationHealth.ready);
    expect(tracker.printerOf('d1'), 'POS-80');

    final later = noon.add(const Duration(minutes: 1));
    tracker.update([station(later, hasProblem: true)], later);
    expect(tracker.healthOf('d1', later), StationHealth.printerProblem);
    final last = later.add(const Duration(minutes: 1));
    tracker.update([station(last, printer: null)], last);
    expect(tracker.healthOf('d1', last), StationHealth.unchecked);
    expect(tracker.healthOf('other', later), StationHealth.unknown);
  });

  test('silence for more than two messages is offline', () {
    final tracker = StationTracker()..update([station(noon)], noon);
    DateTime after(int s) => noon.add(Duration(seconds: s));
    expect(tracker.healthOf('d1', after(140)), StationHealth.ready);
    expect(tracker.healthOf('d1', after(151)), StationHealth.offline);
    // The same message again (another computer changed) is not a new sign.
    tracker.update([station(noon)], after(151));
    expect(tracker.healthOf('d1', after(151)), StationHealth.offline);
  });

  test('a clock that is hours off does not make it offline', () {
    final tracker = StationTracker();
    final wrong = noon.subtract(const Duration(hours: 5));
    tracker.update([station(wrong)], noon);
    expect(tracker.healthOf('d1', noon), StationHealth.checking);
    final next = noon.add(const Duration(minutes: 1));
    tracker.update([station(wrong.add(const Duration(minutes: 1)))], next);
    expect(tracker.healthOf('d1', next), StationHealth.ready);
  });

  test('an old message with nothing after it ends as offline', () {
    final tracker = StationTracker()
      ..update([station(noon.subtract(const Duration(days: 1)))], noon);
    expect(tracker.healthOf('d1', noon), StationHealth.checking);
    expect(
      tracker.healthOf('d1', noon.add(const Duration(seconds: 80))),
      StationHealth.offline,
    );
  });
}
