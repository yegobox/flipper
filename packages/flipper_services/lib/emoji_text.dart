import 'package:flutter/widgets.dart' show StringCharacters;

/// Characters a person sees as an emoji: pictographs, flags and keycaps.
final _emoji = RegExp(
  r'[\p{Extended_Pictographic}\u{1F1E6}-\u{1F1FF}\u20E3]',
  unicode: true,
);

/// Pictographs that are ordinary signs unless U+FE0F asks for the picture.
const _plainSigns = {'©', '®', '™', '‼', '⁉', 'ℹ'};

/// Whether [character], one visible character, is an emoji.
bool isEmoji(String character) =>
    !_plainSigns.contains(character) && _emoji.hasMatch(character);

/// Whether [text] has an emoji. Costs next to nothing for ordinary text, as
/// every name on a receipt goes through it.
bool hasEmoji(String text) {
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    // Below this there are only letters, accents and the signs above, which
    // are a picture only when a later unit says so.
    if (unit >= 0x2010) return emojiParts(text).any((part) => part.isEmoji);
  }
  return false;
}

/// [text] cut into runs of ordinary text and single emojis. A flag, a family
/// or a skin tone is several codes but one emoji.
List<({String text, bool isEmoji})> emojiParts(String text) {
  final parts = <({String text, bool isEmoji})>[];
  final plain = StringBuffer();
  void endPlain() {
    if (plain.isEmpty) return;
    parts.add((text: plain.toString(), isEmoji: false));
    plain.clear();
  }

  for (final character in text.characters) {
    if (isEmoji(character)) {
      endPlain();
      parts.add((text: character, isEmoji: true));
    } else {
      plain.write(character);
    }
  }
  endPlain();
  return parts;
}

/// [text] without its emojis, nor the double spaces they would leave. For
/// printers that only have letters.
String withoutEmoji(String text) {
  if (!hasEmoji(text)) return text;
  final out = StringBuffer();
  var endsInSpace = true;
  var afterEmoji = false;
  for (final part in emojiParts(text)) {
    if (part.isEmoji) {
      afterEmoji = true;
      continue;
    }
    // The space on one side of the emoji goes with it.
    final next = afterEmoji && endsInSpace && part.text.startsWith(' ')
        ? part.text.substring(1)
        : part.text;
    afterEmoji = false;
    if (next.isEmpty) continue;
    out.write(next);
    endsInSpace = next.endsWith(' ');
  }
  return afterEmoji ? out.toString().trimRight() : out.toString();
}
