import 'dart:async';
import 'dart:io';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/desktop_pdf_open.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List _pdf() => Uint8List.fromList('%PDF-1.4 receipt'.codeUnits);

void main() {
  late Directory root;
  late Directory temp;

  setUp(() {
    root = Directory.systemTemp.createTempSync('desktop_pdf_open_');
    temp = Directory(p.join(root.path, 'Temp'))..createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  List<String> tempFiles() =>
      temp.listSync().map((e) => p.basename(e.path)).toList();

  group('openReceiptPdf', () {
    test('opens the copy saved in Documents and writes nothing', () async {
      final bytes = _pdf();
      final saved = File(
        p.join(root.path, 'John_Doe-20261216_101500_3f2a9c1e.pdf'),
      )..writeAsBytesSync(bytes);
      rememberSavedReceipt(bytes, Future.value(saved.path));
      final opened = <String>[];

      final path = await openReceiptPdf(
        bytes: bytes,
        filename: 'John_Doe-20261216_101500.pdf',
        temporaryDirectory: () async => temp,
        openFile: (path) async => opened.add(path),
      );

      expect(path, saved.path);
      expect(opened, [saved.path]);
      expect(tempFiles(), isEmpty);
    });

    test('writes to Temp when the Documents save failed', () async {
      final bytes = _pdf();
      rememberSavedReceipt(bytes, Future.value(null));
      final opened = <String>[];

      final path = await openReceiptPdf(
        bytes: bytes,
        filename: 'John_Doe-20261216_101500.pdf',
        temporaryDirectory: () async => temp,
        openFile: (path) async => opened.add(path),
      );

      expect(path, p.join(temp.path, 'John_Doe-20261216_101500.pdf'));
      expect(opened, [path]);
      expect(File(path!).readAsBytesSync(), bytes);
    });

    test('writes to Temp, adding .pdf, when the PDF was never saved', () async {
      final bytes = _pdf();

      final path = await openReceiptPdf(
        bytes: bytes,
        filename: 'bill',
        temporaryDirectory: () async => temp,
        openFile: (_) async {},
      );

      expect(path, p.join(temp.path, 'bill.pdf'));
      expect(tempFiles(), ['bill.pdf']);
    });

    test('a failed open is logged without the customer in the path', () async {
      final bytes = _pdf();
      final saved = File(
        p.join(root.path, 'Jean_Bosco-20261216_101500_3f2a9c1e.pdf'),
      )..writeAsBytesSync(bytes);
      rememberSavedReceipt(bytes, Future.value(saved.path));

      final path = await openReceiptPdf(
        bytes: bytes,
        filename: 'Jean_Bosco-20261216_101500.pdf',
        temporaryDirectory: () async => temp,
        openFile: (path) async =>
            throw FileSystemException('Cannot open', path),
      );

      expect(path, isNull);
      final logged = talker.history.last.message ?? '';
      expect(logged, contains('could not open the Documents copy'));
      expect(logged, isNot(contains('Jean_Bosco')));
    });

    test('a viewer that fails is logged, never thrown', () async {
      final path = await openReceiptPdf(
        bytes: _pdf(),
        filename: 'x.pdf',
        elapsed: Stopwatch()..start(),
        temporaryDirectory: () async => temp,
        openFile: (_) async =>
            throw StateError('no viewer for /tmp/Temp/x.pdf'),
      );

      expect(path, isNull);
      expect(talker.history.last.message, isNot(contains('x.pdf')));
    });
  });

  group('openPdfBytesOnDesktop', () {
    testWidgets('shows "Opening receipt…" and returns before the viewer', (
      tester,
    ) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      final bytes = _pdf();
      final saved = File(p.join(root.path, 'saved.pdf'))
        ..writeAsBytesSync(bytes);
      // Real async: the open does file I/O, which fake time never finishes,
      // and futures made in the fake zone only settle when it is pumped.
      await tester.runAsync(() async {
        final viewerAsked = Completer<String>();
        final viewerDone = Completer<void>();
        rememberSavedReceipt(bytes, Future.value(saved.path));
        await openPdfBytesOnDesktop(
          bytes: bytes,
          filename: 'receipt-20261216_101500.pdf',
          context: context,
          temporaryDirectory: () async => temp,
          openFile: (path) {
            viewerAsked.complete(path);
            return viewerDone.future;
          },
        );
        // Returned while the viewer is still opening.
        expect(viewerDone.isCompleted, isFalse);
        expect(await viewerAsked.future, saved.path);
        viewerDone.complete();
      });
      await tester.pump();

      expect(find.text(openingReceiptMessage), findsOneWidget);
      expect(tempFiles(), isEmpty);
    });

    test('works without a screen to show feedback on', () async {
      final asked = Completer<String>();

      await openPdfBytesOnDesktop(
        bytes: _pdf(),
        filename: 'r.pdf',
        temporaryDirectory: () async => temp,
        openFile: (path) async => asked.complete(path),
      );

      expect(await asked.future, p.join(temp.path, 'r.pdf'));
    });
  });

  group('openPdfPath', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    ProcessResult exit(int code) => ProcessResult(0, code, '', '');

    test('Windows opens through the shell, not OpenFilex', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final shell = <String>[];
      var openFilex = 0;

      await openPdfPath(
        'C:/r.pdf',
        shellOpen: (path) async {
          shell.add(path);
          return true;
        },
        openFilex: (_) async => openFilex++,
      );

      expect(shell, ['C:/r.pdf']);
      expect(openFilex, 0);
    });

    test('Windows falls back to OpenFilex when the shell refuses', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final fallback = <String>[];

      await openPdfPath(
        'C:/r.pdf',
        shellOpen: (_) async => false,
        openFilex: (path) async => fallback.add(path),
      );

      expect(fallback, ['C:/r.pdf']);
    });

    test('macOS opens in Adobe first', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final runs = <List<String>>[];
      var openFilex = 0;

      await openPdfPath(
        '/r.pdf',
        runProcess: (exe, args) async {
          runs.add([exe, ...args]);
          return exit(0);
        },
        openFilex: (_) async => openFilex++,
      );

      expect(runs, [
        ['open', '-a', 'Adobe Acrobat', '/r.pdf'],
      ]);
      expect(openFilex, 0);
    });

    test('macOS without Adobe uses OpenFilex', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      var runs = 0;
      final fallback = <String>[];

      await openPdfPath(
        '/r.pdf',
        runProcess: (_, _) async {
          runs++;
          return exit(1);
        },
        openFilex: (path) async => fallback.add(path),
      );

      expect(runs, 3);
      expect(fallback, ['/r.pdf']);
    });

    test('Linux uses OpenFilex', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final fallback = <String>[];

      await openPdfPath(
        '/r.pdf',
        shellOpen: (_) async => fail('no shell on Linux'),
        openFilex: (path) async => fallback.add(path),
      );

      expect(fallback, ['/r.pdf']);
    });
  });
}
