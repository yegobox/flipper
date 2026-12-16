import 'dart:io';
import 'dart:typed_data';

import 'package:flipper_dashboard/services/pdf_presentation_service.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory docs;

  setUp(() => docs = Directory.systemTemp.createTempSync('pdf_docs_'));
  tearDown(() => docs.deleteSync(recursive: true));

  final bytes = Uint8List.fromList('%PDF-1.4'.codeUnits);

  test('receipts are written into Documents/Flipper/Receipts', () async {
    final service = PdfPresentationService(
      saveDirectory: () => receiptsDirectory(documents: () async => docs),
    );

    final path = await service.writeToDocuments(bytes, 'r.pdf', null);

    expect(File(path).parent.path, receiptsPathIn(docs.path));
    expect(File(path).readAsBytesSync(), bytes);
  });

  test('a save folder that does not exist yet is created', () async {
    final folder = Directory('${docs.path}${Platform.pathSeparator}new');
    final service = PdfPresentationService(saveDirectory: () async => folder);

    final path = await service.writeToDocuments(bytes, 'q.pdf', null);

    expect(File(path).existsSync(), isTrue);
  });

  test('an existing file is reused, not written again', () async {
    final existing = File('${docs.path}${Platform.pathSeparator}old.pdf')
      ..writeAsStringSync('kept');
    final service = PdfPresentationService(saveDirectory: () async => docs);

    final path = await service.writeToDocuments(bytes, 'x.pdf', existing.path);

    expect(path, existing.path);
    expect(existing.readAsStringSync(), 'kept');
  });
}
