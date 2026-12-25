import 'package:flipper_models/sync/capella/mixins/production_output_mixin.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/work_order_material.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'support/fake_ditto.dart';

// flutter test test/production_output_mixin_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

class _FakeBox extends Fake implements LocalStorage {
  @override
  String? getUserId() => 'u1';
}

class _ProductionSync with CapellaProductionOutputMixin {
  _ProductionSync(this.fake);
  final FakeDitto fake;

  @override
  dynamic get dittoHandle => fake;

  /// Never reached: [dittoHandle] is overridden above.
  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');
}

class _NoDitto extends Fake implements DittoService {
  @override
  Null get dittoInstance => null;
}

class _SyncWithoutDitto with CapellaProductionOutputMixin {
  @override
  DittoService get dittoService => _NoDitto();
}

void main() {
  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_FakeBox());
  });
  tearDown(getIt.reset);

  test('without Ditto a write fails loudly', () async {
    await expectLater(
      _SyncWithoutDitto().createWorkOrder(
        branchId: 'b1',
        businessId: 'biz1',
        variantId: 'bread',
        plannedQuantity: 10,
        targetDate: DateTime(2026, 12, 25),
      ),
      throwsStateError,
    );
  });

  test('a new work order is stored with its raw materials', () async {
    final ditto = FakeDitto();
    ditto.store.seed('variants', {
      '_id': 'bread',
      'id': 'bread',
      'name': 'Bread',
      'unit': 'pcs',
    });

    final order = await _ProductionSync(ditto).createWorkOrder(
      branchId: 'b1',
      businessId: 'biz1',
      variantId: 'bread',
      plannedQuantity: 10,
      targetDate: DateTime(2026, 12, 25),
      materials: const [
        WorkOrderMaterial(
          variantId: 'flour',
          name: 'Flour',
          qtyPerUnit: 0.5,
          unit: 'kg',
        ),
      ],
    );

    expect(order?.variantName, 'Bread');
    expect(order?.materials.single.variantId, 'flour');
    final doc = ditto.store.docs('work_orders').single;
    expect(doc['_id'], order?.id);
    expect(doc['materials'], [
      {'variantId': 'flour', 'name': 'Flour', 'qtyPerUnit': 0.5, 'unit': 'kg'},
    ]);
  });
}
