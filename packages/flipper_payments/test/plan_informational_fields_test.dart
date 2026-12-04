import 'package:flipper_payments/flipper_payments.dart';
import 'package:flutter_test/flutter_test.dart';

/// `plans.months_covered` (generated) and `plans.price_per_month` are
/// informational: the model reads them, billing ignores them.
void main() {
  group('Plan.fromSupabaseJson informational columns', () {
    test('reads months_covered and price_per_month when present', () {
      final plan = Plan.fromSupabaseJson(const {
        'id': 'p1',
        'total_price': 60000,
        'rule': 'monthly',
        'months_covered': 3,
        'price_per_month': 20000,
      });

      expect(plan.monthsCovered, 3);
      expect(plan.pricePerMonth, 20000);
      // Billing fields are untouched by the new columns.
      expect(plan.totalPrice, 60000);
      expect(plan.rule, 'monthly');
    });

    test('accepts numeric values Postgres returns as doubles', () {
      final plan = Plan.fromSupabaseJson(const {
        'id': 'p1',
        'months_covered': 12.0,
        'price_per_month': 15000.0,
      });

      expect(plan.monthsCovered, 12);
      expect(plan.pricePerMonth, 15000);
    });

    test('rows without the columns leave both null', () {
      final plan = Plan.fromSupabaseJson(const {
        'id': 'p1',
        'total_price': 5000,
      });

      expect(plan.monthsCovered, isNull);
      expect(plan.pricePerMonth, isNull);
      expect(plan.totalPrice, 5000);
    });

    test('explicit nulls stay null', () {
      final plan = Plan.fromSupabaseJson(const {
        'id': 'p1',
        'months_covered': null,
        'price_per_month': null,
      });

      expect(plan.monthsCovered, isNull);
      expect(plan.pricePerMonth, isNull);
    });
  });
}
