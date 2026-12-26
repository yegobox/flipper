import 'package:flipper_services/emoji_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('hasEmoji', () {
    test('finds every kind of emoji', () {
      for (final text in [
        'Aline 🦋',
        '❤️',
        '☕',
        '⭐ Shop',
        '🇷🇼',
        '👨‍👩‍👧',
        '👍🏽',
        '1️⃣',
        '©️',
      ]) {
        expect(hasEmoji(text), isTrue, reason: text);
      }
    });

    test('leaves letters, digits and ordinary signs alone', () {
      for (final text in [
        '',
        'Aline',
        'Hélène Ñandú',
        '#1 * 250',
        'Brand© ® ™',
        '“Quoted” – it’s… €5',
        '№ 5 → 6',
        'Алина 田中 محمد',
      ]) {
        expect(hasEmoji(text), isFalse, reason: text);
      }
    });
  });

  test('a flag, a family and a skin tone are one emoji each', () {
    final parts = emojiParts('A🇷🇼👨‍👩‍👧👍🏽 B');
    expect(parts.map((p) => p.text), ['A', '🇷🇼', '👨‍👩‍👧', '👍🏽', ' B']);
    expect(parts.map((p) => p.isEmoji), [false, true, true, true, false]);
  });

  group('withoutEmoji', () {
    test('leaves no stray space', () {
      expect(withoutEmoji('Aline 🦋'), 'Aline');
      expect(withoutEmoji('🦋 Aline'), 'Aline');
      expect(withoutEmoji('Aline 🦋 Uwase'), 'Aline Uwase');
      expect(withoutEmoji('Aline🦋❤️Uwase'), 'AlineUwase');
      expect(withoutEmoji('Aline 🦋 ❤️ 🇷🇼'), 'Aline');
      expect(withoutEmoji('🦋'), '');
    });

    test('keeps the spaces the text had of its own', () {
      expect(withoutEmoji('  Tea 🦋'), '  Tea');
      expect(withoutEmoji('  🦋 Tea'), '  Tea');
      expect(withoutEmoji('Tea 🦋 x  '), 'Tea x  ');
    });

    test('does not touch text without one', () {
      expect(withoutEmoji('  Hélène  Brand© '), '  Hélène  Brand© ');
    });
  });
}
