import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_models/helpers/receipt_printer_autoselect.dart';
import 'package:flipper_services/builtin_printer/builtin_printer_service.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// Prints a receipt when nobody is at this computer: no picker, no dialog.
class UnattendedReceiptPrinter {
  UnattendedReceiptPrinter({
    required this.defaultPrinterName,
    BuiltinPrinterService? builtin,
    this.listPrinters = listPrintersSafely,
    this.listKnown = knownPrinters,
    this.printPdf = _directPrint,
  }) : _builtin = builtin ?? BuiltinPrinterService.instance;

  /// The printer this computer uses for its own receipts, if one is saved.
  final String? Function() defaultPrinterName;
  final BuiltinPrinterService _builtin;
  final Future<List<Printer>> Function({bool refresh}) listPrinters;
  final List<Printer>? Function({Duration? within}) listKnown;
  final Future<bool> Function(Printer printer, Uint8List pdf) printPdf;

  /// As long as this computer gives its own receipts. A printer that never
  /// answers must not hold up the receipts after this one.
  static const submitTimeout = Duration(seconds: 30);

  static Future<bool> _directPrint(Printer printer, Uint8List pdf) async =>
      await Printing.directPrintPdf(
        printer: printer,
        onLayout: (_) async => pdf,
      );

  Future<Printer?> _printer(String? saved) async =>
      _pick(await listPrinters(refresh: true), saved);

  static Printer? _pick(List<Printer> printers, String? saved) {
    final printer = printers.where((p) => p.name == saved).firstOrNull;
    // A saved printer that is gone is a fault to report, not a reason to
    // print a customer's receipt somewhere else.
    if (printer != null || (saved != null && saved.isNotEmpty)) return printer;
    return pickAutoReceiptPrinter(printers);
  }

  /// The printer a receipt would go to, as far as this computer knows. Never
  /// asks the OS: that can freeze the till, and hold up a real receipt.
  ({String? name, bool hasProblem}) expectedPrinter() {
    // A4 receipts never go to the built-in printer.
    final builtin = _builtin.receiptsUseA4 ? null : _builtin.savedTarget;
    if (builtin != null) return (name: builtin.label, hasProblem: false);
    final saved = defaultPrinterName();
    final printer = _pick(listKnown() ?? const [], saved);
    // A fault may have been fixed since; only a fresh look counts.
    final lately = listKnown(within: const Duration(minutes: 10));
    return (
      name: printer?.name ?? (saved == null || saved.isEmpty ? null : saved),
      hasProblem: lately != null && !(printer?.isAvailable ?? false),
    );
  }

  /// Prints a small page that says [lines], where a receipt would go.
  Future<void> printTestPage(List<String> lines) async {
    final builtin = _builtin.receiptsUseA4
        ? null
        : await _builtin.ensureTarget();
    if (builtin != null) {
      final problem = await _builtin.testPrint(target: builtin);
      if (problem != null) throw Exception(problem);
      return;
    }
    final page = pw.Document()
      ..addPage(
        pw.Page(
          pageFormat: PdfPageFormat.roll80,
          build: (_) => pw.Column(
            children: [
              for (final (i, line) in lines.indexed)
                pw.Text(
                  // The built-in fonts only have Latin letters.
                  line.replaceAll(RegExp(r'[^\x20-\xFF]'), '?'),
                  style: i == 0
                      ? pw.TextStyle(fontWeight: pw.FontWeight.bold)
                      : null,
                ),
            ],
          ),
        ),
      );
    await print(await page.save());
  }

  /// Tries what this computer prints its own receipts on: its built-in
  /// printer, then the saved printer, then the only one attached. Throws when
  /// none of them took the receipt.
  ///
  /// Gives up after [submitTimeout] in all, and then sends it nowhere else.
  Future<void> print(Uint8List pdf) {
    var over = false;
    return _print(pdf, () => over).timeout(
      submitTimeout,
      onTimeout: () {
        over = true;
        throw TimeoutException('The printer did not answer.', submitTimeout);
      },
    );
  }

  Future<void> _print(Uint8List pdf, bool Function() isOver) async {
    final escpos = receiptEscPos[pdf];
    if (escpos != null && await _builtin.tryPrint(escpos)) return;

    final saved = defaultPrinterName();
    if (isOver()) return;
    final Printer? printer;
    try {
      printer = await _printer(saved);
    } on TimeoutException {
      // Nothing was sent yet, so this one may be tried again.
      throw Exception('This computer could not list its printers.');
    }
    if (isOver()) return;
    if (printer != null) {
      if (await printPdf(printer, pdf)) return;
      throw Exception('${printer.name} did not take the receipt.');
    }
    if (escpos != null && await _builtin.tryPrint(escpos, probeSerial: true)) {
      return;
    }
    throw Exception(
      saved == null || saved.isEmpty
          ? 'No printer is set up on this computer.'
          : 'The printer $saved is not connected.',
    );
  }
}
