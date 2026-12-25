import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/sync/mixins/stock_mixin.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

// flutter test test/brick_batch_deduct_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _BrickStock with StockMixin {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(getIt.reset);

  // Its own version could go below zero, and said it took what was asked.
  test('Capella takes the stock, and says how much', () async {
    final capella = _Capella();
    final strategies = _Strategies();
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(() => strategies.getStrategy(Strategy.capella)).thenReturn(capella);
    when(
      () => capella.batchDeductStocks({'s1': 5}),
    ).thenAnswer((_) async => {'s1': 2});

    expect(await _BrickStock().batchDeductStocks({'s1': 5}), {'s1': 2});
  });
}
