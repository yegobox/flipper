import 'dart:io';

import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/stock_recount/stock_recount_tokens.dart';
import 'package:flipper_models/sync/utils/bar_mode_utils.dart';
import 'package:flipper_models/sync/utils/hotel_mode_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/features/violet_free_modes_test.dart
//
// Violet is not a Flipper color. Bar, Hotel and stock recount each had it.

bool _isViolet(Color color) {
  final hsl = HSLColor.fromColor(color);
  return hsl.hue >= 235 && hsl.hue <= 315 && hsl.saturation > 0.3;
}

void main() {
  test('the check knows violet from brand blue', () {
    expect(_isViolet(const Color(0xFF7C3AED)), isTrue);
    expect(_isViolet(const Color(0xFF6366F1)), isTrue);
    expect(_isViolet(const Color(0xFF2563EB)), isFalse);
  });

  test('no violet in Bar, Hotel or stock recount', () {
    final literal = RegExp(r'0x([0-9A-Fa-f]{8})\b');
    final named = RegExp(r'Colors\.(deepPurple|purple|indigo)');
    final hits = <String>[
      for (final dir in ['bar_mode', 'hotel_mode', 'stock_recount'])
        for (final file
            in Directory('lib/features/$dir')
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.path.endsWith('.dart')))
          for (final (i, line) in file.readAsLinesSync().indexed)
            if (named.hasMatch(line) ||
                literal
                    .allMatches(line)
                    .any((m) => _isViolet(Color(int.parse(m[1]!, radix: 16)))))
              '${file.path}:${i + 1}: ${line.trim()}',
    ];
    expect(hits, isEmpty);
    expect(barServerColors.map(Color.new).where(_isViolet), isEmpty);
    expect(StockRecountTokens.swatchPalette.where(_isViolet), isEmpty);
  });

  test('staff and item colors stay distinct', () {
    expect(barServerColors.toSet(), hasLength(6));
    expect(StockRecountTokens.swatchPalette.toSet(), hasLength(8));
  });

  test('white initials stay readable on the colors that replaced violet', () {
    final replaced = {
      'item 2': StockRecountTokens.swatchPalette[1],
      'item 7': StockRecountTokens.swatchPalette[6],
      'staff 4': Color(barServerColors[3]),
      'staff 6': Color(barServerColors[5]),
    };
    for (final MapEntry(:key, :value) in replaced.entries) {
      final contrast = 1.05 / (value.computeLuminance() + 0.05);
      expect(contrast, greaterThanOrEqualTo(4.5), reason: key);
    }
  });

  test('no two hotel states look the same', () {
    final rooms = HotelRoomState.values.map(hotelRoomStateColors);
    expect(rooms.map((c) => c.ink).toSet(), hasLength(rooms.length));
    expect(rooms.map((c) => c.tint).toSet(), hasLength(rooms.length));
    final days = HotelDayState.values.map(hotelDayStateColors);
    expect(days.map((c) => c.ink).toSet(), hasLength(days.length));
    expect(days.map((c) => c.tint).toSet(), hasLength(days.length));
  });
}
