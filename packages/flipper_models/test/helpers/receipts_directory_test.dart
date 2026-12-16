import 'dart:io';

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
