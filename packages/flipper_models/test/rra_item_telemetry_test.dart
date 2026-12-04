import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Analytics is not registered here: reporting must still never throw, so a
  // product save can never fail (or wait) because of telemetry.
  test('reports never throw without analytics', () {
    RraItemTelemetry.registered(operation: 'create', variantId: 'v');
    RraItemTelemetry.skipped(operation: 'edit', reason: 'no_ebm_row');
    RraItemTelemetry.failed(
      operation: 'create',
      stage: RraItemStage.saveItems,
      error: Exception('RRA saveItems failed for X: Invalid (901)'),
    );
  });
}
