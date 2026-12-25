import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/work_order.model.dart';

// flutter test test/work_order_materials_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

Map<String, dynamic> _doc([Object? materials]) => {
      'id': 'wo1',
      'branchId': 'b1',
      'businessId': 'biz1',
      'variantId': 'bread',
      'plannedQuantity': 10,
      'targetDate': '2026-12-25T00:00:00.000',
      if (materials != null) 'materials': materials,
    };

void main() {
  test('materials survive the Ditto document', () {
    const flour = WorkOrderMaterial(
      variantId: 'flour',
      name: 'Flour',
      qtyPerUnit: 0.5,
      unit: 'kg',
    );
    final read = WorkOrder.fromJson(_doc([flour.toJson()])).materials.single;
    expect(read.toJson(), flour.toJson());
  });

  test('an order made before materials existed has none', () {
    expect(WorkOrder.fromJson(_doc()).materials, isEmpty);
    expect(WorkOrder.fromJson(_doc('x')).materials, isEmpty);
  });

  test('unusable entries are dropped, whole numbers are read', () {
    final order = WorkOrder.fromJson(_doc([
      {'variantId': 'flour', 'qtyPerUnit': 2},
      {'variantId': '', 'qtyPerUnit': 2},
      {'variantId': 'zero', 'qtyPerUnit': 0},
      {'qtyPerUnit': 2},
      'junk',
    ]));
    expect(order.materials.single.variantId, 'flour');
    expect(order.materials.single.qtyPerUnit, 2.0);
    expect(order.materials.single.name, '');
  });

  test('a copy keeps its materials unless given others', () {
    final order = WorkOrder.fromJson(_doc([
      {'variantId': 'flour', 'name': 'Flour', 'qtyPerUnit': 2},
    ]));
    expect(order.copyWith(status: 'completed').materials, order.materials);
    expect(order.copyWith(materials: const []).materials, isEmpty);
  });
}
