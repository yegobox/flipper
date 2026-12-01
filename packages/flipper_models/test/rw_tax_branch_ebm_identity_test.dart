import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// Items saved under the login default bhfId "00" got "900 Missing Header
// Information" from the VSDC on every edit (saveStockMaster) and re-save
// (saveItems): the branch's device is initialized under its EBM branch ID.
// RWTax now aligns TIN and branch ID with the variant's branch EBM before
// either call. Both calls below stop before any network request (no stock
// quantity / no item type), after the alignment.

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockKeyPad extends Mock implements KeyPadService {}

Ebm _ebm(String branchId, {String bhfId = '04'}) => Ebm(
  bhfId: bhfId,
  tinNumber: 122010961,
  dvcSrlNo: '108754814',
  taxServerUrl: 'https://tax.example/',
  businessId: 'biz1',
  branchId: branchId,
  mrc: 'mrc',
);

Variant _savedUnderLoginDefault({String branchId = 'b1'}) => Variant(
  id: 'v1',
  name: 'Anti fungus 5l',
  branchId: branchId,
  bhfId: '00',
  tin: 122010961,
  itemCd: 'RW2AMCT0000025',
);

void main() {
  late _MockDb db;
  late _MockBox box;

  setUp(() async {
    await getIt.reset();
    db = _MockDb();
    box = _MockBox();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz1');
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((inv) async => _ebm(inv.namedArguments[#branchId] as String));
  });

  tearDown(() async => getIt.reset());

  test('saveStockMaster (an edit) sends the branch EBM branch ID', () async {
    final variant = _savedUnderLoginDefault();
    await RWTax().saveStockMaster(
      variant: variant,
      URI: 'https://tax.example/',
    );
    expect(variant.bhfId, '04');
    expect(variant.tin, 122010961);
  });

  test('saveItems sends the branch EBM branch ID', () async {
    final variant = _savedUnderLoginDefault();
    await RWTax().saveItem(variation: variant, URI: 'https://tax.example/');
    expect(variant.bhfId, '04');
  });

  test("uses the variant's own branch, not the active one", () async {
    // A branch transfer reports the destination's variant.
    when(
      () => db.ebm(
        branchId: 'b2',
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => _ebm('b2', bhfId: '07'));
    final variant = _savedUnderLoginDefault(branchId: 'b2');
    await RWTax().saveStockMaster(
      variant: variant,
      URI: 'https://tax.example/',
    );
    expect(variant.bhfId, '07');
    verify(() => db.ebm(branchId: 'b2', fetchRemote: false)).called(1);
  });

  test('a failed EBM lookup keeps what the variant carries', () async {
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenThrow(StateError('ditto closed'));
    final variant = _savedUnderLoginDefault();
    await RWTax().saveStockMaster(
      variant: variant,
      URI: 'https://tax.example/',
    );
    expect(variant.bhfId, '00');
  });
}
