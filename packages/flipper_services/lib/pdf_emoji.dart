import 'dart:async';
import 'dart:ui' as ui;

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/emoji_text.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' as painting;
import 'package:pdf/widgets.dart' as pw;

/// An emoji as this computer draws it. Sizes are per unit of font size.
typedef EmojiPicture = ({
  pw.ImageProvider image,
  double width,
  double height,

  /// How far it reaches below the line the letters stand on.
  double below,
});

/// Emojis for PDFs.
///
/// A PDF font has no emojis, and the `pdf` package draws one code at a time, so
/// a flag or a family would fall apart. Flutter draws each one instead, in the
/// computer's own style, and [pdfText] puts the picture in the text.
///
/// Await [prepare] before building the page; building cannot wait.
abstract final class PdfEmoji {
  /// A receipt must not wait for its emojis. One that is late is left out, and
  /// is there for the next receipt.
  static const _limit = Duration(milliseconds: 300);

  /// Drawn at this size: sharp on paper, and small in the file.
  static const _drawnAt = 72.0;

  static const _kept = 64;

  /// In the order they were last used.
  static final _pictures = <String, EmojiPicture>{};
  static final _drawing = <String, Future<void>>{};

  @visibleForTesting
  static Future<EmojiPicture> Function(String emoji) draw = drawEmoji;

  @visibleForTesting
  static void debugReset() {
    _pictures.clear();
    _drawing.clear();
    draw = drawEmoji;
  }

  /// Draws the emojis in [texts] that were not drawn before. Never throws.
  static Future<void> prepare(Iterable<String?> texts) async {
    Set<String>? needed;
    for (final text in texts) {
      if (text == null || !hasEmoji(text)) continue;
      for (final part in emojiParts(text)) {
        if (part.isEmoji) (needed ??= {}).add(part.text);
      }
    }
    if (needed == null) return;
    // The ones just used go last. Room is made from the front, so another
    // receipt that is still loading its logos keeps its pictures.
    var room = _kept;
    for (final emoji in needed) {
      final picture = _pictures.remove(emoji);
      if (picture == null) {
        room--;
      } else {
        _pictures[emoji] = picture;
      }
    }
    for (final emoji in _pictures.keys.toList()) {
      if (_pictures.length <= room || needed.contains(emoji)) break;
      _pictures.remove(emoji);
    }
    final missing = [
      for (final emoji in needed)
        if (!_pictures.containsKey(emoji)) _drawing[emoji] ??= _draw(emoji),
    ];
    if (missing.isEmpty) return;
    await Future.wait(missing).timeout(
      _limit,
      onTimeout: () {
        talker.warning('[pdf_emoji] printing without late emojis');
        return const [];
      },
    );
  }

  static Future<void> _draw(String emoji) async {
    try {
      _pictures[emoji] = await draw(emoji);
    } catch (e, s) {
      talker.warning('[pdf_emoji] an emoji could not be drawn', e, s);
    } finally {
      // Its own future is still running here, so not awaited.
      unawaited(_drawing.remove(emoji));
    }
  }

  @visibleForTesting
  static Future<EmojiPicture> drawEmoji(String emoji) async {
    final painter = painting.TextPainter(
      text: painting.TextSpan(
        text: emoji,
        style: const painting.TextStyle(
          fontSize: _drawnAt,
          color: painting.Color(0xFF000000),
        ),
      ),
      textDirection: painting.TextDirection.ltr,
    )..layout();
    ui.Picture? picture;
    ui.Image? image;
    try {
      final width = painter.width.ceil();
      final height = painter.height.ceil();
      final recorder = ui.PictureRecorder();
      painter.paint(ui.Canvas(recorder), ui.Offset.zero);
      picture = recorder.endRecording();
      image = await picture.toImage(width, height);
      final pixels = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      final baseline = painter.computeDistanceToActualBaseline(
        painting.TextBaseline.alphabetic,
      );
      return (
        image: pw.RawImage(
          bytes: pixels!.buffer.asUint8List(),
          width: width,
          height: height,
        ),
        width: width / _drawnAt,
        height: height / _drawnAt,
        below: (height - baseline) / _drawnAt,
      );
    } finally {
      image?.dispose();
      picture?.dispose();
      painter.dispose();
    }
  }
}

/// [pw.Text] that also shows emojis, once [PdfEmoji.prepare] has drawn them.
/// One that could not be drawn is left out, rather than shown as an empty box.
/// [style] needs its font size.
pw.Widget pdfText(String text, {pw.TextStyle? style, pw.TextAlign? textAlign}) {
  if (!hasEmoji(text)) return pw.Text(text, style: style, textAlign: textAlign);
  final size = style?.fontSize ?? pw.TextStyle.defaultStyle().fontSize!;
  return pw.RichText(
    textAlign: textAlign,
    text: pw.TextSpan(
      style: style,
      children: [
        for (final part in emojiParts(text))
          if (!part.isEmoji)
            pw.TextSpan(text: part.text)
          else if (PdfEmoji._pictures[part.text] case final picture?)
            pw.WidgetSpan(
              baseline: -picture.below * size,
              child: pw.Image(
                picture.image,
                width: picture.width * size,
                height: picture.height * size,
              ),
            ),
      ],
    ),
  );
}
