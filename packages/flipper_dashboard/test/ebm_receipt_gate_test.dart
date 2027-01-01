import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flipper_dashboard/utils/ebm_receipt_gate.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// Deliberately does not import `test_helpers/mocks.dart`: that pulls in
// `flipper_services/local_notification_service.dart`, which currently fails to
// compile against the resolved `flutter_local_notifications`.
class _MockCapella extends Mock implements DatabaseSyncInterface {}

class MockBox extends Mock implements LocalStorage {
  @override
  String defaultCurrency() => 'USD';
}

class MockSyncStrategy extends Mock implements SyncStrategy {}

const _businessId = 'biz-1';
const _branchId = 'branch-1';

/// Guards the purchase-code prompt in [PreviewCartMixin]: a business whose sale
/// never reaches RRA must not be asked for an EBM purchase code.
void main() {
  late _MockCapella capella;
  late MockBox box;
  late MockSyncStrategy strategy;

  Ebm _ebm({String? taxServerUrl = 'https://ebm.example'}) => Ebm(
    bhfId: '00',
    tinNumber: 123456789,
    dvcSrlNo: 'dvc',
    businessId: _businessId,
    branchId: _branchId,
    mrc: 'mrc',
    taxServerUrl: taxServerUrl,
  );

  setUp(() async {
    await getIt.reset();

    capella = _MockCapella();
    box = MockBox();
    strategy = MockSyncStrategy();

    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');

    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);

    // Happy path: EBM-registered, VAT-enabled branch with a tax server.
    when(() => box.getBusinessId()).thenReturn(_businessId);
    when(() => box.getBranchId()).thenReturn(_branchId);
    when(() => box.stopTaxService()).thenReturn(false);
    when(() => box.bhfId()).thenAnswer((_) async => '00');
    when(
      () => capella.isTaxEnabled(businessId: _businessId, branchId: _branchId),
    ).thenAnswer((_) async => true);
    when(
      () => capella.ebm(branchId: _branchId),
    ).thenAnswer((_) async => _ebm());
  });

  test('signs for a VAT-enabled branch with a tax server', () async {
    expect(await ebmWillSignReceipt(), isTrue);
  });

  test('does not sign for a non-VAT business', () async {
    when(
      () => capella.isTaxEnabled(businessId: _businessId, branchId: _branchId),
    ).thenAnswer((_) async => false);

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign when the branch has no tax server url', () async {
    when(
      () => capella.ebm(branchId: _branchId),
    ).thenAnswer((_) async => _ebm(taxServerUrl: null));

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign when there is no EBM record for the branch', () async {
    when(() => capella.ebm(branchId: _branchId)).thenAnswer((_) async => null);

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign while the tax service is stopped', () async {
    when(() => box.stopTaxService()).thenReturn(true);

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign when the device has no bhfId', () async {
    when(() => box.bhfId()).thenAnswer((_) async => null);

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign when branch id is missing', () async {
    when(() => box.getBranchId()).thenReturn(null);

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('does not sign when the tax-enabled lookup throws', () async {
    when(
      () => capella.isTaxEnabled(businessId: _businessId, branchId: _branchId),
    ).thenThrow(Exception('ditto unavailable'));

    expect(await ebmWillSignReceipt(), isFalse);
  });

  test('fetchRemote false reads only the cached EBM row', () async {
    when(
      () => capella.ebm(branchId: _branchId, fetchRemote: false),
    ).thenAnswer((_) async => _ebm());

    expect(await ebmWillSignReceipt(fetchRemote: false), isTrue);
    verifyNever(() => capella.ebm(branchId: _branchId));
  });

  // Server-owned `ebms.purchase_code_required`: off skips the dialog.
  group('branchRequiresPurchaseCode', () {
    // The gate reads the cached row; ebmWillSignReceipt refreshed it.
    void cached(Future<Ebm?> Function() answer) => when(
      () => capella.ebm(branchId: _branchId, fetchRemote: false),
    ).thenAnswer((_) => answer());

    test('required by default (flag unset on the EBM row)', () async {
      cached(() async => _ebm());
      expect(await branchRequiresPurchaseCode(), isTrue);
    });

    test('not required when the branch turned it off', () async {
      cached(() async => _ebm()..purchaseCodeRequired = false);
      expect(await branchRequiresPurchaseCode(), isFalse);
      verifyNever(() => capella.ebm(branchId: _branchId));
    });

    test(
      'still required with no EBM row, no branch or a failed lookup',
      () async {
        cached(() async => null);
        expect(await branchRequiresPurchaseCode(), isTrue);

        cached(() async => throw Exception('offline'));
        expect(await branchRequiresPurchaseCode(), isTrue);

        when(() => box.getBranchId()).thenReturn(null);
        expect(await branchRequiresPurchaseCode(), isTrue);
      },
    );

    test('a lookup that never answers falls back to asking', () {
      fakeAsync((clock) {
        cached(() => Completer<Ebm?>().future);
        bool? result;
        branchRequiresPurchaseCode().then((v) => result = v);
        clock.elapse(purchaseCodeLookupTimeout + const Duration(seconds: 1));
        expect(result, isTrue);
      });
    });
  });
}
