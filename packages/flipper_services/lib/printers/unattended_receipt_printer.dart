import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_models/helpers/receipt_printer_autoselect.dart';
import 'package:flipper_services/builtin_printer/builtin_printer_service.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:printing/printing.dart';

/// Prints a receipt when nobody is at this computer: no picker, no dialog.
class UnattendedReceiptPrinter {
  UnattendedReceiptPrinter({
    required this.defaultPrinterName,
    BuiltinPrinterService? builtin,
    this.listPrinters = listPrintersSafely,
    this.printPdf = _directPrint,
  }) : _builtin = builtin ?? BuiltinPrinterService.instance;

  /// The printer this computer uses for its own receipts, if one is saved.
  final String? Function() defaultPrinterName;
  final BuiltinPrinterService _builtin;
  final Future<List<Printer>> Function({bool refresh}) listPrinters;
  final Future<bool> Function(Printer printer, Uint8List pdf) printPdf;

  /// As long as this computer gives its own receipts. A printer that never
  /// answers must not hold up the receipts after this one.
  static const submitTimeout = Duration(seconds: 30);

  static Future<bool> _directPrint(Printer printer, Uint8List pdf) async =>
      await Printing.directPrintPdf(
        printer: printer,
        onLayout: (_) async => pdf,
      );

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
    final List<Printer> printers;
    try {
      printers = await listPrinters(refresh: true);
    } on TimeoutException {
      // Nothing was sent yet, so this one may be tried again.
      throw Exception('This computer could not list its printers.');
    }
    if (isOver()) return;
    var printer = printers.where((p) => p.name == saved).firstOrNull;
    // A saved printer that is gone is a fault to report, not a reason to
    // print a customer's receipt somewhere else.
    if (printer == null && (saved == null || saved.isEmpty)) {
      printer = pickAutoReceiptPrinter(printers);
    }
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
