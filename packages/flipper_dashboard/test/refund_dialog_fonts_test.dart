import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// flutter test test/refund_dialog_fonts_test.dart
//
// The app runs with GoogleFonts runtime fetching off and Outfit not bundled,
// so a hard-coded Outfit or monospace face made the Refund dialog look unlike
// the rest of the app. Its text inherits the theme font; amounts use tabular
// figures in that font.

void main() {
  const files = [
    'lib/Refund.dart',
    'lib/RefundReasonForm.dart',
    'lib/widgets/sale_line_items.dart',
    'lib/services/transaction_refund_service.dart',
  ];

  for (final path in files) {
    test('$path uses the app font', () {
      final source = File(path).readAsStringSync();
      expect(source, isNot(contains('GoogleFonts.')));
      expect(source, isNot(contains('FlipperFonts.mono')));
      expect(source, isNot(contains("fontFamily: 'monospace'")));
    });
  }
}
