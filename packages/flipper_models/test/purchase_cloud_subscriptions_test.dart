import 'package:flipper_models/sync/branch_catalog_cloud_sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ditto.dart';

void main() {
  test('a till learns which months are closed in Books', () {
    final specs = purchaseCloudSubscriptionSpecs(
      branchId: 'br',
      businessId: 'biz',
    );
    expect(specs.map((s) => s.key), [
      'suppliers|br',
      'purchases|br',
      'accounting_documents|biz',
      'bill_payments|biz',
      'fiscal_periods|biz',
    ]);
    expect(specs.last.args, {'businessId': 'biz'});
    expect(specs.every((s) => s.sql.contains(' WHERE ')), isTrue);
  });

  test('a till subscribes once, and not without a branch', () async {
    final ditto = FakeDitto();
    Future<void> subscribe(String branchId) => ensurePurchaseCloudSubscriptions(
      ditto: ditto,
      branchId: branchId,
      businessId: 'biz',
    );
    await subscribe('');
    expect(ditto.sync.registered, isEmpty);
    await subscribe('br');
    await subscribe('br');
    expect(ditto.sync.registered, hasLength(5));
    expect(ditto.sync.registered.last.dql, contains('fiscal_periods'));
  });

  test('without a business only the branch collections are read', () {
    final specs = purchaseCloudSubscriptionSpecs(branchId: 'br');
    expect(specs.map((s) => s.key), ['suppliers|br', 'purchases|br']);
  });
}
