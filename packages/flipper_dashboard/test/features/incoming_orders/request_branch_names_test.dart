import 'package:flipper_dashboard/features/incoming_orders/widgets/request_branch_names.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/inventory_request_doc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  InventoryRequest request({String? main, String? sub}) => InventoryRequest(
    id: 'r1',
    branchId: 'b',
    mainBranchName: main,
    subBranchName: sub,
  );

  test('the stored names win over a lookup', () {
    final r = request(main: 'Rwamagana Factory', sub: 'Demo Shop');
    expect(supplierBranchName(r, lookedUp: 'Other'), 'Rwamagana Factory');
    expect(requesterBranchName(r, lookedUp: 'Other'), 'Demo Shop');
  });

  test('requests without stored names fall back to the lookup', () {
    final r = request();
    expect(supplierBranchName(r, lookedUp: 'Looked up'), 'Looked up');
    expect(requesterBranchName(r, lookedUp: 'Looked up'), 'Looked up');
    expect(supplierBranchName(r), isNull);
    expect(requesterBranchName(request(sub: '  ')), isNull);
  });

  test('names survive the Ditto document round trip', () {
    final r = inventoryRequestFromDitto({
      '_id': 'r1',
      'branchId': 'b',
      'mainBranchName': 'Rwamagana Factory',
      'subBranchName': 'Demo Shop',
    });
    expect(r.mainBranchName, 'Rwamagana Factory');
    expect(r.subBranchName, 'Demo Shop');
  });
}
