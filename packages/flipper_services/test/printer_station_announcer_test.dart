import 'dart:async';

import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_services/printer_station_announcer.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/printer_station_announcer_test.dart
//
// How the other tills know this computer can print for them.
void main() {
  testWidgets('says it is there at once, then every minute, until stopped', (
    tester,
  ) async {
    final said = <PrinterStation>[];
    var printer = (name: 'POS-80', hasProblem: false);
    final announcer = PrinterStationAnnouncer(
      announce: (s) async => said.add(s),
      printer: () => printer,
    )..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump();
    expect(said.single.toDoc(), containsPair('printer', 'POS-80'));
    expect(said.single.deviceId, 'd1');

    printer = (name: 'POS-80', hasProblem: true);
    await tester.pump(const Duration(minutes: 1));
    expect(PrinterStation.fromDoc(said.last.toDoc()).hasProblem, isTrue);

    announcer.stop();
    await tester.pump(const Duration(minutes: 5));
    expect(said, hasLength(2));
  });

  testWidgets('a store that is slow or fails does not end it', (tester) async {
    final slow = Completer<void>();
    var said = 0;
    final announcer = PrinterStationAnnouncer(
      announce: (_) => ++said == 1 ? slow.future : Future.value(),
      printer: () => (name: null, hasProblem: false),
    )..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump(const Duration(minutes: 1));
    expect(said, 1, reason: 'one at a time');
    slow.completeError(StateError('Ditto closing'));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(said, 2);
    announcer.stop();
  });
}
