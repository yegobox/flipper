import 'package:flipper_models/helpers/receipt_copy_repair.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/receipt_copy_repair_test.dart

void main() {
  group('fixedReceiptCopySubTotal', () {
    test('a copy saved at twice its sale goes back to the sale', () {
      // The copy: 32,000 set, then 32,000 of lines added again.
      expect(
        fixedReceiptCopySubTotal(subTotal: 64000, linesTotal: 32000),
        32000,
      );
      // The refund: 40,000 set, then 40,000 of lines.
      expect(
        fixedReceiptCopySubTotal(subTotal: 80000, linesTotal: 40000),
        40000,
      );
    });

    test(
      'a sale whose total differs from its lines is matched on the sale',
      () {
        // Sale 30,000 after a discount on 32,000 of lines: 30,000 + 32,000.
        expect(
          fixedReceiptCopySubTotal(
            subTotal: 62000,
            linesTotal: 32000,
            originalSubTotal: 30000,
          ),
          30000,
        );
      },
    );

    test('a row already repaired, on any till, is left alone', () {
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 32000,
          linesTotal: 32000,
          originalSubTotal: 32000,
        ),
        isNull,
      );
    });

    test('rows without the doubling signature are left alone', () {
      expect(
        fixedReceiptCopySubTotal(subTotal: 50000, linesTotal: 32000),
        isNull,
      );
      expect(fixedReceiptCopySubTotal(subTotal: 64000, linesTotal: 0), isNull);
      expect(fixedReceiptCopySubTotal(subTotal: 0, linesTotal: 32000), isNull);
    });

    test('rounding of a few francs still matches', () {
      expect(
        fixedReceiptCopySubTotal(subTotal: 64000.5, linesTotal: 32000),
        32000.5,
      );
    });
  });
}
