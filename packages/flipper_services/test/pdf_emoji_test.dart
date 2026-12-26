import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_services/pdf_emoji.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

EmojiPicture _picture() => (
  image: pw.RawImage(bytes: Uint8List(4), width: 1, height: 1),
  width: 1.2,
  height: 1.1,
  below: 0.2,
);

List<pw.InlineSpan> _spans(pw.Widget text) =>
    ((text as pw.RichText).text as pw.TextSpan).children!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const style = pw.TextStyle(fontSize: 10);
  late List<String> drawn;

  setUp(() {
    drawn = [];
    PdfEmoji.debugReset();
    PdfEmoji.draw = (emoji) async {
      drawn.add(emoji);
      return _picture();
    };
  });
  tearDown(PdfEmoji.debugReset);

  test('text without an emoji is a plain Text and draws nothing', () async {
    await PdfEmoji.prepare(['Aline', 'Hélène', 'Brand©', null, '']);
    expect(drawn, isEmpty);
    expect(pdfText('Hélène', style: style), isA<pw.Text>());
  });

  test('puts each emoji in the text, sized to the font', () async {
    await PdfEmoji.prepare(['Aline 🦋 B']);
    final spans = _spans(pdfText('Aline 🦋 B', style: style));
    expect((spans[0] as pw.TextSpan).text, 'Aline ');
    expect((spans[2] as pw.TextSpan).text, ' B');
    final emoji = spans[1] as pw.WidgetSpan;
    expect(emoji.baseline, -2);
    final image = emoji.child as pw.Image;
    expect(image.width, 12);
    expect(image.height, 11);
  });

  test('draws each emoji once, also for later and parallel receipts', () async {
    await Future.wait([
      PdfEmoji.prepare(['A 🦋🦋', 'B 🇷🇼']),
      PdfEmoji.prepare(['C 🦋']),
    ]);
    await PdfEmoji.prepare(['D 🇷🇼']);
    expect(drawn, ['🦋', '🇷🇼']);
  });

  test('one that cannot be drawn is left out, and tried again', () async {
    PdfEmoji.draw = (emoji) async {
      drawn.add(emoji);
      throw StateError('no font');
    };
    await PdfEmoji.prepare(['Aline 🦋']);
    expect(_spans(pdfText('Aline 🦋', style: style)), hasLength(1));
    await PdfEmoji.prepare(['Aline 🦋']);
    expect(drawn, hasLength(2));
  });

  test('a slow one does not hold up the receipt', () async {
    final slow = Completer<EmojiPicture>();
    PdfEmoji.draw = (_) => slow.future;
    final waited = Stopwatch()..start();
    await PdfEmoji.prepare(['Aline 🦋']);
    expect(waited.elapsedMilliseconds, inInclusiveRange(250, 2000));
    expect(_spans(pdfText('Aline 🦋', style: style)), hasLength(1));

    slow.complete(_picture());
    await pumpEventQueue();
    expect(_spans(pdfText('Aline 🦋', style: style)), hasLength(2));
  });

  group('when it makes room', () {
    String emoji(int i) => String.fromCharCode(0x1F400 + i);
    bool isKept(int i) => _spans(pdfText(emoji(i), style: style)).isNotEmpty;

    test('lets go of the one used longest ago', () async {
      await PdfEmoji.prepare([for (var i = 0; i < 64; i++) emoji(i)]);
      await PdfEmoji.prepare([emoji(64)]);
      expect(isKept(0), isFalse);
      expect([for (var i = 1; i <= 64; i++) isKept(i)], everyElement(isTrue));
    });

    test('keeps those of a receipt still being made', () async {
      await PdfEmoji.prepare([for (var i = 0; i < 50; i++) emoji(i)]);
      // The first receipt loads its logos while the second one is prepared.
      await PdfEmoji.prepare([emoji(0)]);
      await PdfEmoji.prepare([for (var i = 50; i < 66; i++) emoji(i)]);
      expect(isKept(0), isTrue);
      expect(isKept(64), isTrue);
    });
  });

  test('draws a real picture that a PDF can hold', () async {
    PdfEmoji.debugReset();
    await PdfEmoji.prepare(['🦋']);
    final spans = _spans(pdfText('🦋', style: style));
    expect(spans, hasLength(1));
    final doc = pw.Document()
      ..addPage(pw.Page(build: (_) => pdfText('🦋', style: style)));
    expect(await doc.save(), isNotEmpty);
  });
}
