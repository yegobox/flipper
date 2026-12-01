import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/all_models.dart';

void main() {
  group('rraItemsRegisteredLocally', () {
    test('true after saveItems-only progress', () {
      final variant = Variant(
        id: 'v1',
        name: 'Tea',
        branchId: 'b1',
        itemCd: 'RW2CTBJ0000001',
        stockSynchronized: false,
        ebmSynced: false,
      );
      expect(rraItemsRegisteredLocally(variant), isTrue);
    });

    test('false when fully synced', () {
      final variant = Variant(
        id: 'v1',
        name: 'Tea',
        branchId: 'b1',
        itemCd: 'RW2CTBJ0000001',
        stockSynchronized: true,
        ebmSynced: true,
      );
      expect(rraItemsRegisteredLocally(variant), isFalse);
    });
  });

  group('applyBranchEbmIdentity', () {
    Ebm ebm({String bhfId = '04', int tin = 122010961}) => Ebm(
      bhfId: bhfId,
      tinNumber: tin,
      dvcSrlNo: '108754814',
      businessId: 'biz',
      branchId: 'b1',
      mrc: '',
    );

    test('replaces the login default "00" with the branch EBM branch ID', () {
      // The device-level box bhfId starts as "00"; the VSDC answered
      // "900 Missing Header Information" for an item sent under it.
      final variant = Variant(
        id: 'v1',
        name: 'Anti fungus 5l',
        branchId: 'b1',
        bhfId: '00',
        tin: 122010961,
      );
      expect(applyBranchEbmIdentity(variant, ebm()), isTrue);
      expect(variant.bhfId, '04');
      expect(variant.tin, 122010961);
    });

    test('fills a missing TIN and branch ID', () {
      final variant = Variant(id: 'v1', name: 'Tea', branchId: 'b1');
      expect(applyBranchEbmIdentity(variant, ebm()), isTrue);
      expect(variant.bhfId, '04');
      expect(variant.tin, 122010961);
    });

    test('replaces a TIN from another business', () {
      final variant = Variant(
        id: 'v1',
        name: 'Tea',
        branchId: 'b1',
        bhfId: '04',
        tin: 999909695,
      );
      expect(applyBranchEbmIdentity(variant, ebm()), isTrue);
      expect(variant.tin, 122010961);
    });

    test('leaves a variant that already matches untouched', () {
      final variant = Variant(
        id: 'v1',
        name: 'Tea',
        branchId: 'b1',
        bhfId: '04',
        tin: 122010961,
      );
      expect(applyBranchEbmIdentity(variant, ebm()), isFalse);
    });

    test('keeps the variant branch ID when the EBM row has none', () {
      final variant = Variant(
        id: 'v1',
        name: 'Tea',
        branchId: 'b1',
        bhfId: '02',
        tin: 122010961,
      );
      applyBranchEbmIdentity(variant, ebm(bhfId: '  '));
      expect(variant.bhfId, '02');
    });
  });

  group('isTransientRraNetworkError', () {
    test('detects timeout failures', () {
      expect(
        isTransientRraNetworkError(Exception('Connection timeout occurred.')),
        isTrue,
      );
    });
  });
}
