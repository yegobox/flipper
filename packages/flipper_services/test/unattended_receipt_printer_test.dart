import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_services/builtin_printer/builtin_printer_service.dart';
import 'package:flipper_services/printers/unattended_receipt_printer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';

// flutter test test/unattended_receipt_printer_test.dart
//
// Receipts another till sends used to stop at a printer picker nobody was
// there to answer.

class _Builtin extends Fake implements BuiltinPrinterService {
  @override
  PrinterTarget? savedTarget;
  bool found = false;
  bool foundByProbing = false;
  final probes = <bool>[];
  PrinterTarget? attached;
  @override
  bool receiptsUseA4 = false;
  String? testProblem;
  final tested = <PrinterTarget?>[];

  @override
  Future<PrinterTarget?> ensureTarget({bool probeSerial = false}) async =>
      savedTarget ?? attached;

  @override
  Future<String?> testPrint({PrinterTarget? target}) async {
    tested.add(target);
    return testProblem;
  }

  @override
  Future<bool> tryPrint(Uint8List escpos, {bool probeSerial = false}) async {
    probes.add(probeSerial);
    return found || (probeSerial && foundByProbing);
  }
}

void main() {
  const till = Printer(url: 'till', name: 'POS-80');
  const office = Printer(url: 'office', name: 'Office Laser');
  const toFile = Printer(url: 'pdf', name: 'Microsoft Print to PDF');

  late _Builtin builtin;
  late List<String> printedOn;
  late bool accepts;

  setUp(() {
    builtin = _Builtin();
    printedOn = [];
    accepts = true;
  });

  Future<void> print({
    String? saved,
    List<Printer> attached = const [],
    bool escpos = false,
  }) {
    final pdf = Uint8List.fromList([1]);
    if (escpos) receiptEscPos[pdf] = Uint8List.fromList([2]);
    return UnattendedReceiptPrinter(
      defaultPrinterName: () => saved,
      builtin: builtin,
      listPrinters: ({bool refresh = false}) async => attached,
      printPdf: (printer, _) async {
        printedOn.add(printer.name);
        return accepts;
      },
    ).print(pdf);
  }

  test('a built-in printer takes it first', () async {
    builtin.found = true;
    await print(escpos: true, saved: 'POS-80', attached: [till]);
    expect(printedOn, isEmpty);
  });

  test('otherwise the printer this computer saved', () async {
    await print(saved: 'POS-80', attached: [office, till]);
    expect(printedOn, ['POS-80']);
  });

  test('none saved: the only one that prints on paper', () async {
    await print(attached: [toFile, till]);
    expect(printedOn, ['POS-80']);
  });

  test('a saved printer that is gone is said, not swapped for another', () {
    expect(
      print(saved: 'POS-80', attached: [office]),
      throwsA(predicate((e) => '$e'.contains('POS-80 is not connected'))),
    );
    expect(printedOn, isEmpty);
  });

  test('no printer, or too many to choose from', () {
    for (final attached in [
      <Printer>[],
      [till, office],
    ]) {
      expect(
        print(saved: '', attached: attached),
        throwsA(predicate((e) => '$e'.contains('No printer is set up'))),
      );
    }
  });

  test('says which printer a receipt would go to without asking the OS', () {
    (String?, bool) expected(
      String? saved,
      List<Printer>? known, {
      bool lately = true,
    }) {
      final printer = UnattendedReceiptPrinter(
        defaultPrinterName: () => saved,
        builtin: builtin,
        listPrinters: ({bool refresh = false}) => fail('asked the OS'),
        listKnown: ({Duration? within}) =>
            within == null || lately ? known : null,
      ).expectedPrinter();
      return (printer.name, printer.hasProblem);
    }

    expect(expected('POS-80', null), ('POS-80', false));
    expect(expected('', null), (null, false));
    expect(expected('POS-80', [office, till]), ('POS-80', false));
    expect(expected(null, [toFile, till]), ('POS-80', false));
    expect(expected('POS-80', [office]), ('POS-80', true));
    expect(expected(null, []), (null, true));
    expect(
      expected('POS-80', [
        const Printer(url: 'till', name: 'POS-80', isAvailable: false),
      ]),
      ('POS-80', true),
    );
    // Some time ago: what worked still counts, a fault may be fixed by now.
    expect(expected(null, [till], lately: false), ('POS-80', false));
    expect(expected('POS-80', [office], lately: false), ('POS-80', false));
    expect(expected(null, [], lately: false), (null, false));

    builtin.savedTarget = PrinterTarget.parallel('LPT1');
    expect(expected(null, []), (builtin.savedTarget!.label, false));
    builtin.receiptsUseA4 = true;
    expect(expected('Office Laser', [office]), ('Office Laser', false));
    expect(builtin.probes, isEmpty);
  });

  test('a test page goes the way a receipt does', () async {
    Future<void> testPage() => UnattendedReceiptPrinter(
      defaultPrinterName: () => 'POS-80',
      builtin: builtin,
      listPrinters: ({bool refresh = false}) async => [till],
      printPdf: (printer, pdf) async {
        expect(String.fromCharCodes(pdf.take(4)), '%PDF');
        printedOn.add(printer.name);
        return accepts;
      },
    ).printTestPage(['TEST', 'Till 2 \u4e2d']);
    await testPage();
    expect(printedOn, ['POS-80']);

    builtin.savedTarget = PrinterTarget.parallel('LPT1');
    await testPage();
    expect(printedOn, ['POS-80'], reason: 'the built-in printer took it');
    // Attached, but not saved yet: a receipt would find it too.
    final lpt2 = builtin.attached = PrinterTarget.parallel('LPT2');
    builtin.savedTarget = null;
    await testPage();
    expect(builtin.tested.last, lpt2);
    expect(printedOn, ['POS-80']);

    builtin.receiptsUseA4 = true;
    await testPage();
    expect(printedOn, ['POS-80', 'POS-80'], reason: 'A4 goes to Windows');

    builtin
      ..receiptsUseA4 = false
      ..testProblem = 'No paper';
    await expectLater(
      testPage(),
      throwsA(predicate((e) => '$e'.contains('No paper'))),
    );
  });

  test('a printer that refuses the receipt is a failure', () {
    accepts = false;
    expect(
      print(attached: [till]),
      throwsA(predicate((e) => '$e'.contains('did not take'))),
    );
  });

  testWidgets('a printer that never answers does not hold up the next one', (
    tester,
  ) async {
    Object? error;
    final printing = UnattendedReceiptPrinter(
      defaultPrinterName: () => null,
      builtin: builtin,
      listPrinters: ({refresh = false}) async => [till],
      printPdf: (_, _) => Completer<bool>().future,
    ).print(Uint8List(0));
    unawaited(printing.catchError((Object e) => error = e));
    await tester.pump();
    await tester.pump(UnattendedReceiptPrinter.submitTimeout);
    expect(error, isA<TimeoutException>());
  });

  testWidgets('time is up while still looking: printed nowhere later', (
    tester,
  ) async {
    Object? error;
    final looking = Completer<List<Printer>>();
    final printing = UnattendedReceiptPrinter(
      defaultPrinterName: () => null,
      builtin: builtin,
      listPrinters: ({refresh = false}) => looking.future,
      printPdf: (printer, _) async {
        printedOn.add(printer.name);
        return true;
      },
    ).print(Uint8List(0));
    unawaited(printing.catchError((Object e) => error = e));
    await tester.pump(UnattendedReceiptPrinter.submitTimeout);
    expect(error, isA<TimeoutException>());
    looking.complete([till]);
    await tester.pump();
    expect(printedOn, isEmpty);
  });

  test('printers that cannot be listed: nothing was sent, so try again', () {
    expect(
      UnattendedReceiptPrinter(
        defaultPrinterName: () => null,
        builtin: builtin,
        listPrinters: ({refresh = false}) async =>
            throw TimeoutException('spooler'),
        printPdf: (_, _) async => true,
      ).print(Uint8List(0)),
      throwsA(isNot(isA<TimeoutException>())),
    );
  });

  test('last of all, a built-in printer on a serial port', () async {
    builtin.foundByProbing = true;
    await print(escpos: true);
    expect(builtin.probes, [false, true]);
    expect(printedOn, isEmpty);
  });
}
