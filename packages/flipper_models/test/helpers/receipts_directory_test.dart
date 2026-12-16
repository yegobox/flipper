import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('receipts live in <documents>/Flipper/Receipts', () {
    final sep = Platform.pathSeparator;
    expect(
      receiptsPathIn('${sep}docs'),
      '${sep}docs${sep}Flipper${sep}Receipts',
    );
  });

  test('receiptsDirectory creates the folder', () async {
    final docs = Directory.systemTemp.createTempSync('receipt_docs_');
    addTearDown(() => docs.deleteSync(recursive: true));

    final dir = await receiptsDirectory(documents: () async => docs);

    expect(dir.path, receiptsPathIn(docs.path));
    expect(dir.existsSync(), isTrue);
  });

  group('savedReceiptPath', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('saved_receipt_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Uint8List pdf() => Uint8List.fromList('%PDF'.codeUnits);

    test('is the file the PDF was saved to', () async {
      final bytes = pdf();
      final file = File(p.join(dir.path, 'a.pdf'))..writeAsBytesSync(bytes);
      rememberSavedReceipt(bytes, Future.value(file.path));

      expect(await savedReceiptPath(bytes), file.path);
    });

    test('waits for a save that is still writing', () async {
      final bytes = pdf();
      final file = File(p.join(dir.path, 'b.pdf'))..writeAsBytesSync(bytes);
      final writing = Completer<String?>();
      rememberSavedReceipt(bytes, writing.future);

      final lookup = savedReceiptPath(bytes);
      writing.complete(file.path);

      expect(await lookup, file.path);
    });

    test('is null for the same bytes in another list', () async {
      final file = File(p.join(dir.path, 'c.pdf'))..writeAsBytesSync(pdf());
      rememberSavedReceipt(pdf(), Future.value(file.path));

      expect(await savedReceiptPath(pdf()), isNull);
    });

    test('is null when the save failed', () async {
      final bytes = pdf();
      rememberSavedReceipt(bytes, Future.value(null));

      expect(await savedReceiptPath(bytes), isNull);
    });

    test('is null when the saved file is gone', () async {
      final bytes = pdf();
      rememberSavedReceipt(bytes, Future.value(p.join(dir.path, 'gone.pdf')));

      expect(await savedReceiptPath(bytes), isNull);
    });

    test('is null when the save takes longer than the wait', () async {
      final bytes = pdf();
      rememberSavedReceipt(bytes, Completer<String?>().future);

      expect(
        await savedReceiptPath(bytes, wait: const Duration(milliseconds: 10)),
        isNull,
      );
    });
  });

  group('receiptErrorForLog', () {
    const path =
        '/docs/Flipper/Receipts/Jean_Bosco-20261216_101500_3f2a9c1e.pdf';

    test('a file error keeps its message and OS error, not the path', () {
      final text = receiptErrorForLog(
        const FileSystemException(
          'Cannot open file',
          path,
          OSError('Access is denied.', 5),
        ),
      );

      expect(text, contains('Cannot open file'));
      expect(text, contains('Access is denied.'));
      expect(text, isNot(contains('Jean_Bosco')));
    });

    test('a file error without an OS error', () {
      expect(
        receiptErrorForLog(const FileSystemException('Gone', path)),
        'FileSystemException: Gone',
      );
    });

    test('a process error keeps its message and code, not the arguments', () {
      final text = receiptErrorForLog(
        ProcessException('open', ['-a', 'Adobe Acrobat', path], 'failed', 2),
      );

      expect(text, 'ProcessException: failed (code 2)');
    });

    test('any other error has every given name replaced', () {
      final text = receiptErrorForLog(
        Exception('upload failed for https://r2/invoices-b1/Jean_Bosco.pdf'),
        names: [null, '', 'Jean_Bosco.pdf'],
      );

      expect(
        text,
        'Exception: upload failed for https://r2/invoices-b1/<receipt>',
      );
    });
  });

  group('moveLegacyReceiptsIn', () {
    late Directory docs;
    late String receipts;

    setUp(() {
      docs = Directory.systemTemp.createTempSync('receipt_docs_');
      receipts = receiptsPathIn(docs.path);
    });
    tearDown(() => docs.deleteSync(recursive: true));

    File write(String name, {DateTime? modified, String text = '%PDF'}) {
      final file = File(p.join(docs.path, name))..writeAsStringSync(text);
      if (modified != null) file.setLastModifiedSync(modified);
      return file;
    }

    test('moves a receipt written at the time in its name', () {
      write('20250301_101500.pdf', modified: DateTime(2025, 3, 1, 10, 15, 1));

      expect(moveLegacyReceiptsIn(docs.path), 1);
      expect(
        File(p.join(docs.path, '20250301_101500.pdf')).existsSync(),
        false,
      );
      expect(File(p.join(receipts, '20250301_101500.pdf')).existsSync(), true);
    });

    test('leaves other files and look-alikes whose times disagree', () {
      write('report.pdf', modified: DateTime(2025, 3, 1, 10, 15));
      write('Scan_20250301_101500.pdf', modified: DateTime(2025, 3, 1, 10, 15));
      write('20250301_101500.pdf', modified: DateTime(2025, 6, 9, 8));

      expect(moveLegacyReceiptsIn(docs.path), 0);
      expect(docs.listSync().whereType<File>(), hasLength(3));
    });

    test('never overwrites a receipt already in the folder', () {
      Directory(receipts).createSync(recursive: true);
      File(p.join(receipts, '20250301_101500.pdf')).writeAsStringSync('new');
      write(
        '20250301_101500.pdf',
        modified: DateTime(2025, 3, 1, 10, 15),
        text: 'old',
      );

      expect(moveLegacyReceiptsIn(docs.path), 0);
      expect(
        File(p.join(receipts, '20250301_101500.pdf')).readAsStringSync(),
        'new',
      );
      expect(File(p.join(docs.path, '20250301_101500.pdf')).existsSync(), true);
    });

    test('a Documents folder that cannot be listed is null, not 0', () {
      expect(moveLegacyReceiptsIn(p.join(docs.path, 'nope')), isNull);
    });
  });

  test('movedReceiptPath points a queued receipt at the receipts folder', () {
    final docsPath = p.join(Directory.systemTemp.path, 'docs');
    expect(
      movedReceiptPath(p.join(docsPath, '20250301_101500.pdf')),
      p.join(receiptsPathIn(docsPath), '20250301_101500.pdf'),
    );
  });

  group('moveLegacyReceiptsOnce', () {
    late Directory docs;
    const flag = 'legacy_receipts_moved_v1';

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      docs = Directory.systemTemp.createTempSync('receipt_docs_');
    });
    tearDown(() => docs.deleteSync(recursive: true));

    void writeOld(String name, DateTime at) => File(p.join(docs.path, name))
      ..writeAsStringSync('%PDF')
      ..setLastModifiedSync(at);

    test('moves old receipts and marks the device done', () async {
      writeOld('20250301_101500.pdf', DateTime(2025, 3, 1, 10, 15));

      expect(await moveLegacyReceiptsOnce(documents: () async => docs), 1);
      expect(
        File(
          p.join(receiptsPathIn(docs.path), '20250301_101500.pdf'),
        ).existsSync(),
        isTrue,
      );
      expect((await SharedPreferences.getInstance()).getBool(flag), isTrue);
    });

    test('runs only once per device', () async {
      await moveLegacyReceiptsOnce(documents: () async => docs);
      writeOld('20250302_090000.pdf', DateTime(2025, 3, 2, 9));

      expect(await moveLegacyReceiptsOnce(documents: () async => docs), isNull);
      expect(File(p.join(docs.path, '20250302_090000.pdf')).existsSync(), true);
    });

    test('an unlistable Documents folder is retried next launch', () async {
      final missing = Directory(p.join(docs.path, 'not-mounted'));

      expect(
        await moveLegacyReceiptsOnce(documents: () async => missing),
        isNull,
      );
      expect((await SharedPreferences.getInstance()).getBool(flag), isNull);

      writeOld('20250301_101500.pdf', DateTime(2025, 3, 1, 10, 15));
      expect(await moveLegacyReceiptsOnce(documents: () async => docs), 1);
    });

    test('a failing Documents lookup is caught and retried', () async {
      expect(
        await moveLegacyReceiptsOnce(
          documents: () async => throw const FileSystemException('no docs'),
        ),
        isNull,
      );
      expect((await SharedPreferences.getInstance()).getBool(flag), isNull);
    });
  });

  group('findQueuedReceipt', () {
    late Directory docs;

    setUp(() => docs = Directory.systemTemp.createTempSync('receipt_docs_'));
    tearDown(() => docs.deleteSync(recursive: true));

    test('returns the file where it was queued', () async {
      final queued = File(p.join(docs.path, 'a.pdf'))..writeAsStringSync('x');

      expect((await findQueuedReceipt(queued.path))?.path, queued.path);
    });

    test('follows a receipt the move took to the receipts folder', () async {
      final queuedPath = p.join(docs.path, 'a.pdf');
      final moved = File(p.join(receiptsPathIn(docs.path), 'a.pdf'))
        ..createSync(recursive: true);

      expect((await findQueuedReceipt(queuedPath))?.path, moved.path);
    });

    test('is null when the receipt is gone from both places', () async {
      expect(await findQueuedReceipt(p.join(docs.path, 'a.pdf')), isNull);
    });
  });
}
