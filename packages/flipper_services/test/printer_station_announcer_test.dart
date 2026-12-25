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
    String? printer = 'POS-80';
    final announcer = PrinterStationAnnouncer(
      announce: (s) async => said.add(s),
      findPrinter: () async => printer,
    )..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump();
    expect(said.single.toDoc(), containsPair('printer', 'POS-80'));
    expect(said.single.deviceId, 'd1');

    printer = null;
    await tester.pump(const Duration(minutes: 1));
    expect(said.last.printer, isNull);

    announcer.stop();
    await tester.pump(const Duration(minutes: 5));
    expect(said, hasLength(2));
  });

  testWidgets('a slow answer for the old branch is dropped, and a failure '
      'does not end it', (tester) async {
    final said = <String>[];
    final slow = Completer<String?>();
    var asked = 0;
    final announcer = PrinterStationAnnouncer(
      announce: (s) async {
        said.add(s.branchId);
        if (said.length == 1) throw StateError('Ditto closing');
      },
      findPrinter: () => asked++ == 0 ? slow.future : Future.value('POS-80'),
    )..start(branchId: 'b1', deviceId: 'd1');
    // Still asking after a minute: it is not asked a second time.
    await tester.pump(const Duration(minutes: 1));
    expect(asked, 1);

    announcer.start(branchId: 'b2', deviceId: 'd1');
    slow.complete('POS-80');
    await tester.pump();
    expect(said, ['b2']);
    await tester.pump(const Duration(minutes: 1));
    expect(said, ['b2', 'b2']);
    announcer.stop();
  });
}
