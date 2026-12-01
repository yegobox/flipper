import 'dart:async';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_models/sync/capella/reference_data_ditto.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/rw_tax_tax_config_cache_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// The sale path (mapItemToJson) caches tax rates per branch and type. A read
// that started before a save must not put the replaced rate back into the
// cache after the save cleared it.

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockKeyPad extends Mock implements KeyPadService {}

Configurations _rate(double pct) => Configurations(
  id: 'cfg-b',
  taxType: 'B',
  taxPercentage: pct,
  businessId: 'biz1',
  branchId: 'b1',
);

TransactionItem _item() => TransactionItem(
  name: 'Sugar',
  qty: 1,
  price: 1180,
  discount: 0,
  prc: 1180,
  taxTyCd: 'B',
  ttCatCd: '1',
);

void main() {
  late _MockDb db;

  setUp(() async {
    await getIt.reset();
    TaxConfigCache.forgetBranch(null);
    db = _MockDb();
    final box = _MockBox();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz1');
  });

  tearDown(() async {
    TaxConfigCache.forgetBranch(null);
    await getIt.reset();
  });

  test('a read caches the rate it found', () async {
    when(
      () => db.getByTaxType(taxtype: 'B'),
    ).thenAnswer((_) async => _rate(18));
    await RWTax().mapItemToJson(_item(), bhfId: '00');
    expect(TaxConfigCache.get('b1', 'B')?.taxPercentage, 18);
  });

  test('a read overtaken by a save does not refill the cache', () async {
    final slowRead = Completer<Configurations?>();
    when(
      () => db.getByTaxType(taxtype: 'B'),
    ).thenAnswer((_) => slowRead.future);

    final mapping = RWTax().mapItemToJson(_item(), bhfId: '00');
    await Future<void>.delayed(Duration.zero);
    // A save lands while the read is in flight and drops the branch.
    TaxConfigCache.forgetBranch('b1');
    slowRead.complete(_rate(18)); // the rate the save replaced
    await mapping;

    expect(TaxConfigCache.get('b1', 'B'), isNull);
  });
}
