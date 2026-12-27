import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pdf/pdf.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:printing/printing.dart';
// The seam for a printer that takes or refuses a job; not exported.
// ignore: implementation_imports
import 'package:printing/src/interface.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/receipt_sent_message_test.dart
//
// What the cashier is told after a receipt goes straight to a printer.

const _printer = Printer(url: 'pos-58', name: 'POS-58');

class _Box extends Fake implements LocalStorage {
  final values = <String, String>{};

  @override
  String? readString({required String key}) => values[key];

  @override
  Future<void> writeString({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  bool? readBool({required String key}) => null;

  @override
  int? readInt({required String key}) => null;

  @override
  String defaultCurrency() => 'RWF';
}

class _Printing extends Mock
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  bool refuses = false;

  /// Printers asked, and copies that went through.
  final asked = <String?>[];
  int printed = 0;

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
    bool windowsModernDialog,
    PrinterPaper? paper,
  ) async {
    asked.add(printer?.name);
    if (refuses) throw Exception('printer is off');
    await onLayout(format);
    printed++;
    return true;
  }
}

class _Till with TransactionMixinOld {}

void main() {
  late _Printing printing;
  late PrintingPlatform original;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(
      _Box()..values['defaultPrinter'] = _printer.name,
    );
    getIt.registerSingleton<KeyPadService>(KeyPadService());
    original = PrintingPlatform.instance;
    PrintingPlatform.instance = printing = _Printing();
    debugResetPrinterDirectory();
    debugPrinterLister = () async => [_printer];
  });

  tearDown(() async {
    PrintingPlatform.instance = original;
    debugResetPrinterDirectory();
    await getIt.reset();
  });

  /// Prints a receipt from a page; [inPicker] acts on the printer picker.
  Future<void> printReceipt(
    WidgetTester tester, {
    Future<void> Function()? inPicker,
    String Function(String)? notSentMessage,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext page;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              page = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final done = _Till().printing(
      Uint8List.fromList([1, 2, 3]),
      page,
      alwaysShowPicker: inPicker != null,
      pdfFilename: 'receipt.pdf',
      notSentMessage: notSentMessage,
    );
    await tester.pumpAndSettle();
    await inPicker?.call();
    await tester.pumpAndSettle();
    await done;
    await tester.pumpAndSettle();
  }

  /// The message's icon, which tells a success from a problem.
  Finder icon(IconData icon) =>
      find.descendant(of: find.byType(SnackBar), matching: find.byIcon(icon));

  testWidgets('one copy on the saved printer', (tester) async {
    await printReceipt(tester);
    expect(printing.printed, 1);
    expect(find.text('Sent 1 copy to POS-58'), findsOneWidget);
    expect(icon(Icons.check_circle_rounded), findsOneWidget);
  });

  testWidgets('several copies from the picker', (tester) async {
    await printReceipt(
      tester,
      inPicker: () async {
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pump();
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pump();
        await tester.tap(find.text('Print receipt'));
      },
    );
    expect(printing.printed, 3);
    expect(printing.asked, everyElement('POS-58'));
    expect(find.text('Sent 3 copies to POS-58'), findsOneWidget);
    expect(icon(Icons.check_circle_rounded), findsOneWidget);
  });

  testWidgets('a refused receipt warns and says where to reprint it', (
    tester,
  ) async {
    printing.refuses = true;
    await printReceipt(tester);
    expect(printing.asked, ['POS-58']);
    expect(
      find.text(
        'Sale completed. The receipt could not be sent to POS-58 — reprint '
        'it from Tickets.',
      ),
      findsOneWidget,
    );
    expect(icon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.textContaining('Sent '), findsNothing);
  });

  testWidgets('a refused print that is no sale uses its own words', (
    tester,
  ) async {
    printing.refuses = true;
    await printReceipt(
      tester,
      notSentMessage: (name) => 'The bill did not reach $name.',
    );
    expect(printing.asked, ['POS-58']);
    expect(find.text('The bill did not reach POS-58.'), findsOneWidget);
    expect(icon(Icons.warning_amber_rounded), findsOneWidget);
  });
}
