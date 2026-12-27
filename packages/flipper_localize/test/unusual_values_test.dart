import 'dart:convert';
import 'dart:io';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Texts that read well for the usual value, and once read wrongly for another.
void main() {
  FlipperAppLocalizations texts(String language) =>
      lookupFlipperAppLocalizations(Locale(language));

  group('French uses the singular for 0 too', () {
    test('so an empty cart has 0 articles, not 1', () {
      final fr = texts('fr');
      expect(fr.cartItemCount(0), '0 article');
      expect(fr.cartItemCount(1), '1 article');
      expect(fr.cartItemCount(2), '2 articles');
    });

    test('so no singular has a fixed 1', () {
      final arb = File('lib/l10n/app_fr.arb').readAsStringSync();
      final singular = RegExp(r'(?:=1|\bone)\s*\{((?:[^{}]|\{[^{}]*\})*)\}');
      final fixed = [
        for (final text in (jsonDecode(arb) as Map<String, dynamic>).entries)
          if (text.value is String)
            for (final match in singular.allMatches(text.value as String))
              if (match[1]!.contains(RegExp(r'\b1\b'))) text.key,
      ];
      expect(fixed, isEmpty, reason: 'show the value, as in {count} article');
    });
  });

  test('a period reads right in a sentence, today as well', () {
    final en = texts('en');
    final today = en.perfWindowTodayLower;
    final days = en.perfWindowLastDays(30);
    expect(en.perfCompletedSalesIn(5, today), '5 completed sales today');
    expect(
      en.perfCompletedSalesIn(5, days),
      '5 completed sales in the last 30 days',
    );
    expect(en.perfDeadItems(3, today), '3 items with stock and no sales today');
    expect(
      en.perfEveryItemSold(today),
      'Every item in stock sold at least once today',
    );
    expect(en.perfMovementMeasuredOver(today), 'Movement measured today');

    final fr = texts('fr');
    expect(
      fr.perfCompletedSalesIn(5, fr.perfWindowTodayLower),
      "5 ventes finalisées aujourd'hui",
    );
    expect(
      fr.perfCompletedSalesIn(5, fr.perfWindowLastDays(30)),
      '5 ventes finalisées sur les 30 derniers jours',
    );
  });
}
