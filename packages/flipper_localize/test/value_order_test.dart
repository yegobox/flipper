import 'dart:convert';
import 'dart:io';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Callers pass a text's values by position. Nearly all are strings, so a
/// caller that expects another order still compiles, and shows the values in
/// each other's place.
///
/// A method therefore takes its values in the order the English text reads,
/// except for these, whose callers already pass them like this. The order is
/// the one of `placeholders` in `app_en.arb`; a value missing there goes last.
const _takenOtherwise = {
  'booksAmountDue': ['amount', 'id', 'who'],
  'booksAsOfPeriod': ['currency', 'period'],
  'booksBalancedDrCr': ['cr', 'dr'],
  'booksBalancedEquation': ['amount', 'total'],
  'booksBankRecSubtitle': ['bank', 'currency', 'period'],
  'booksBillPartPaidMessage': ['amount', 'balance', 'who'],
  'booksDashSubtitle': ['currency', 'period'],
  'booksDashSubtitleEntity': ['currency', 'entity', 'period'],
  'booksEntryCreatedMatchedDetail': ['amount', 'category', 'ref'],
  'booksInvoicePaidMessage': ['amount', 'who'],
  'booksMatchDifferentAccountBody': ['account', 'amount', 'bankCode', 'code'],
  'booksOutstanding': ['amount', 'name'],
  'booksPeriodCloseSubtitle': ['currency', 'period'],
  'booksStatementLinesLoaded': ['count', 'source'],
  'incomingOrdersQtyRatio': ['requested', 'approved'],
  'personalGoalBannerSavedAcross': ['count', 'amount'],
};

void main() {
  test('every method takes its values in the order they read', () {
    final arb = File('lib/l10n/app_en.arb').readAsStringSync();
    final texts = jsonDecode(arb) as Map<String, dynamic>;
    final generated = File('lib/src/l10n/flipper_app_localizations.dart');
    final methods = RegExp(r'^  String (\w+)\(([^)]+)\);', multiLine: true);

    final taken = {
      for (final method in methods.allMatches(generated.readAsStringSync()))
        method[1]!: [
          for (final value in RegExp(r'\w+ (\w+)').allMatches(method[2]!))
            value[1]!,
        ],
    };
    // Also shows that the methods above were really found.
    expect(taken.keys, containsAll(_takenOtherwise.keys));

    final wrong = <String>[];
    for (final MapEntry(key: name, value: values) in taken.entries) {
      final text = texts[name] as String;
      int place(String value) => text.indexOf(RegExp('\\{\\s*$value\\b'));
      final expected =
          _takenOtherwise[name] ??
          ([...values]..sort((a, b) => place(a).compareTo(place(b))));
      if (!listEquals(values, expected)) {
        wrong.add('$name takes $values, not $expected');
      }
    }
    expect(wrong, isEmpty);
  });

  test('texts that once showed their values in the wrong place', () {
    final en = lookupFlipperAppLocalizations(const Locale('en'));
    expect(
      en.cartUnsavedMany('Rice', 'Sugar', '3'),
      startsWith('Rice, Sugar and 3 more could not be saved'),
    );
    expect(
      en.reportPeriodRange('1 Oct', '31 Oct'),
      'Report Period: 1 Oct - 31 Oct',
    );
    expect(
      en.reportSaleItemLine('Rice', '2', '500', '1000'),
      'Rice\n  Qty: 2 × 500\n  Total: 1000',
    );
    expect(en.pdfSavedTo('Receipt', 'r.pdf'), 'Receipt saved to r.pdf.');
    expect(
      en.booksVatSubtitle('18', 'Oct 2026'),
      'VAT at 18% (Rwanda standard) · period Oct 2026',
    );
  });
}
