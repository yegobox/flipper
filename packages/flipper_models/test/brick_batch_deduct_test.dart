import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/mixins/stock_mixin.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/brick_batch_deduct_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

class _BrickStock with StockMixin {
  final updates = <(String, double?, bool)>[];

  @override
  Future<void> updateStock({
    required String stockId,
    double? qty,
    double? rsdQty,
    double? initialStock,
    bool? ebmSynced,
    double? currentStock,
    double? value,
    bool appending = false,
    DateTime? lastTouched,
    double? observedQty,
  }) async => updates.add((stockId, currentStock, appending));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('deducts each stock and says what was taken', () async {
    final sync = _BrickStock();

    expect(await sync.batchDeductStocks({'s1': 2, 's2': 0}), {'s1': 2.0});
    expect(sync.updates, [('s1', -2.0, true)]);
  });
}
