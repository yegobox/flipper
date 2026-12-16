import 'dart:io';

import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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

    test('a missing Documents folder moves nothing', () {
      expect(moveLegacyReceiptsIn(p.join(docs.path, 'nope')), 0);
    });
  });

  test('movedReceiptPath points a queued receipt at the receipts folder', () {
    final docsPath = p.join(Directory.systemTemp.path, 'docs');
    expect(
      movedReceiptPath(p.join(docsPath, '20250301_101500.pdf')),
      p.join(receiptsPathIn(docsPath), '20250301_101500.pdf'),
    );
  });
}
