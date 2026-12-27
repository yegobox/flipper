import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessenger;

import 'dart:async';
import 'dart:io';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flipper_services/shell_open/shell_open.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:universal_platform/universal_platform.dart';

/// Adobe app names on macOS, tried in order when opening a saved PDF.
const _kMacOsAdobeAppNames = [
  'Adobe Acrobat',
  'Adobe Acrobat Reader',
  'Adobe Acrobat Reader DC',
];

/// What the snackbar says the moment Save as PDF is chosen.
const openingReceiptMessage = 'Opening receipt…';

/// Opens a receipt PDF in a viewer for "Save as PDF" on desktop.
///
/// The copy the receipt package already saved in `Documents/Flipper/Receipts`
/// is opened (see [savedReceiptPath]), so nothing is written at click time.
/// Only when that save failed is [bytes] written to Temp as [filename].
///
/// Returns as soon as the open has started: the viewer can take seconds to
/// appear, and nothing on the till waits for it. With a mounted [context] an
/// "Opening receipt…" snackbar shows at once. [temporaryDirectory] and
/// [openFile] stand in for the Temp lookup and the viewer in tests.
Future<void> openPdfBytesOnDesktop({
  required Uint8List bytes,
  required String filename,
  BuildContext? context,
  @visibleForTesting Future<Directory> Function()? temporaryDirectory,
  @visibleForTesting Future<void> Function(String path)? openFile,
}) async {
  if (kIsWeb || !UniversalPlatform.isDesktop) {
    throw UnsupportedError('openPdfBytesOnDesktop is desktop-only');
  }
  final elapsed = Stopwatch()..start();
  if (context != null && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showFlipperMessage(
      openingReceiptMessage,
      duration: Duration(seconds: 2),
    );
  }
  unawaited(
    openReceiptPdf(
      bytes: bytes,
      filename: filename,
      elapsed: elapsed,
      temporaryDirectory: temporaryDirectory,
      openFile: openFile,
    ),
  );
}

/// The open behind [openPdfBytesOnDesktop]: the saved Documents copy, else a
/// Temp copy. Returns the path it opened, or null when it could not. Never
/// throws: nobody waits for it.
///
/// Logs the time since [elapsed] started (the picker's answer) to the shell
/// call returning. The path is not logged: it carries the customer's name.
@visibleForTesting
Future<String?> openReceiptPdf({
  required Uint8List bytes,
  required String filename,
  Stopwatch? elapsed,
  Future<Directory> Function()? temporaryDirectory,
  Future<void> Function(String path)? openFile,
}) async {
  final clock = elapsed ?? (Stopwatch()..start());
  var from = 'Documents';
  String? path;
  try {
    path = await savedReceiptPath(bytes);
    if (path == null) {
      from = 'Temp';
      final safeName = filename.toLowerCase().endsWith('.pdf')
          ? filename
          : '$filename.pdf';
      final dir = await (temporaryDirectory ?? getTemporaryDirectory)();
      path = '${dir.path}${Platform.pathSeparator}$safeName';
      await File(path).writeAsBytes(bytes, flush: true);
    }
    await (openFile ?? openPdfPath)(path);
    talker.info(
      '[receipt_presentation] Save as PDF: opened the $from copy '
      '${clock.elapsedMilliseconds} ms after the picker',
    );
    return path;
  } catch (e) {
    final reason = receiptErrorForLog(
      e,
      names: [path, if (path != null) p.basename(path), filename],
    );
    talker.warning(
      '[receipt_presentation] Save as PDF: could not open the $from copy '
      '(${clock.elapsedMilliseconds} ms after the picker): $reason',
    );
    return null;
  }
}

/// Opens the PDF at [path] in the platform's viewer.
///
/// Windows asks the shell directly ([shellOpenFile]) and uses `OpenFilex` only
/// when the shell refused. macOS tries Adobe Acrobat / Reader first. Linux and
/// the fallbacks use `OpenFilex`. [shellOpen], [runProcess] and [openFilex]
/// stand in for the platform calls in tests.
Future<void> openPdfPath(
  String path, {
  @visibleForTesting Future<bool> Function(String path)? shellOpen,
  @visibleForTesting
  Future<ProcessResult> Function(String executable, List<String> arguments)?
  runProcess,
  @visibleForTesting Future<Object?> Function(String path)? openFilex,
}) async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      if (await (shellOpen ?? shellOpenFile)(path)) return;
    case TargetPlatform.macOS:
      for (final appName in _kMacOsAdobeAppNames) {
        final result = await (runProcess ?? Process.run)('open', [
          '-a',
          appName,
          path,
        ]);
        if (result.exitCode == 0) return;
      }
    default:
      break;
  }
  await (openFilex ?? OpenFilex.open)(path);
}
