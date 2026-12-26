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
      announce: (s) async {
        said.add(s);
        return null;
      },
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
    final slow = Completer<String?>();
    var said = 0;
    final announcer = PrinterStationAnnouncer(
      announce: (_) => ++said == 1 ? slow.future : Future.value(null),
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

  testWidgets('two computers with one id: exactly one gives it up', (
    tester,
  ) async {
    String? there = 'z: how this app ran last time';
    final gone = <String>[];
    var isBusy = true;
    PrinterStationAnnouncer computer(String run) => PrinterStationAnnouncer(
      run: run,
      announce: (station) async {
        final before = there;
        there = station.run;
        return before;
      },
      printer: () => (name: null, hasProblem: false),
      onSharedId: () async {
        gone.add(run);
        if (isBusy) throw StateError('in the middle of a receipt');
      },
    );
    final a = computer('a')..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump(const Duration(minutes: 1));
    // Another branch is still the same run of the app.
    a.start(branchId: 'b2', deviceId: 'd1');
    await tester.pump(const Duration(seconds: 30));
    expect(gone, isEmpty);

    final b = computer('b')..start(branchId: 'b2', deviceId: 'd1');
    await tester.pump(const Duration(seconds: 35));
    expect(gone, ['a']);
    isBusy = false;
    await tester.pump(const Duration(minutes: 1));
    expect(gone, ['a', 'a'], reason: 'asks again');
    a.stop();
    await tester.pump(const Duration(minutes: 3));
    expect(gone, ['a', 'a'], reason: 'the other one stays');
    b.stop();
  });

  testWidgets('giving up an id that hangs does not silence it', (tester) async {
    var said = 0;
    var asked = 0;
    final announcer = PrinterStationAnnouncer(
      run: 'a',
      announce: (_) async {
        said++;
        return 'b';
      },
      printer: () => (name: null, hasProblem: false),
      onSharedId: () {
        asked++;
        return Completer<void>().future;
      },
    )..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    announcer.stop();
    expect((said, asked), (4, 1));
  });

  testWidgets('an answer that comes after it stopped is ignored', (
    tester,
  ) async {
    final slow = Completer<String?>();
    var said = 0;
    var asked = 0;
    final announcer = PrinterStationAnnouncer(
      run: 'a',
      announce: (_) => ++said == 1 ? Future.value(null) : slow.future,
      printer: () => (name: null, hasProblem: false),
      onSharedId: () async => asked++,
    )..start(branchId: 'b1', deviceId: 'd1');
    await tester.pump(const Duration(minutes: 1));
    expect(said, 2);
    announcer.stop();
    slow.complete('b');
    await tester.pump();
    expect(asked, 0);
  });
}
