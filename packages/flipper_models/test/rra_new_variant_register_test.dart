import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/repository.dart';

class _FakeTax extends Mock implements TaxApi {
  RwApiResponse itemResponse = RwApiResponse(resultCd: '000', resultMsg: 'ok');
  @override
  Future<RwApiResponse> saveItem({
    required Variant variation,
    required String URI,
  }) async => itemResponse;
}

class _FakeAnalytics extends Mock implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];
  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async => events.add((eventName, properties));
}

class _FakeRepo extends Mock implements Repository {}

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

  group('registerVariantWithRraForAdd reports to PostHog', () {
    late _FakeTax tax;
    late _FakeAnalytics analytics;
    late _FakeRepo repo;
    final ebm = Ebm(
      bhfId: '04',
      tinNumber: 122010961,
      dvcSrlNo: '1',
      businessId: 'biz',
      branchId: 'b1',
      mrc: '',
    );
    // A service (itemTyCd 3) stops after saveItems, so no stock calls.
    Variant service() => Variant(
      id: 'v1',
      name: 'Haircut',
      branchId: 'b1',
      itemTyCd: '3',
      taxTyCd: 'D',
      itemCd: 'RW2NTBJ0000001',
    );

    setUpAll(() {
      registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
    });

    setUp(() async {
      await services_locator.getIt.reset();
      tax = _FakeTax();
      analytics = _FakeAnalytics();
      repo = _FakeRepo();
      services_locator.getIt.registerSingleton<TaxApi>(tax);
      services_locator.getIt.registerSingleton<ProductAnalytics>(analytics);
      when(
        () => repo.upsert<Variant>(any()),
      ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    });
    tearDown(() async => services_locator.getIt.reset());

    Future<void> register(String operation) => registerVariantWithRraForAdd(
      repository: repo,
      branchId: 'b1',
      variantToSave: service(),
      variantInput: service(),
      serverUrl: 'http://x/',
      ebm: ebm,
      operation: operation,
    );

    test(
      'accepted item reports rra_item_registered with the operation',
      () async {
        await register('edit');
        expect(analytics.events.single.$1, AnalyticsEvents.rraItemRegistered);
        expect(analytics.events.single.$2['operation'], 'edit');
      },
    );

    test('rejected item reports rra_item_failed with stage and code', () async {
      tax.itemResponse = RwApiResponse(
        resultCd: '901',
        resultMsg: 'Invalid item',
      );
      await expectLater(register('create'), throwsException);
      final (name, props) = analytics.events.single;
      expect(name, AnalyticsEvents.rraItemFailed);
      expect(props['stage'], 'saveItems');
      expect(props['result_cd'], '901');
      expect(props.containsKey('result_msg'), isFalse);
      expect(props['operation'], 'create');
    });

    test('a product name containing ": " is never sent', () async {
      // Splitting the exception text at ": " used to expose "Secret".
      final v = service()..name = 'Acme: Secret Sauce';
      tax.itemResponse = RwApiResponse(resultCd: '901', resultMsg: 'Invalid');
      await expectLater(
        registerVariantWithRraForAdd(
          repository: repo,
          branchId: 'b1',
          variantToSave: v,
          variantInput: service(),
          serverUrl: 'http://x/',
          ebm: ebm,
        ),
        throwsA(isA<RraRegistrationException>()),
      );
      final props = analytics.events.single.$2;
      expect(props.containsKey('result_msg'), isFalse);
      expect(
        props.values.whereType<String>().join('|'),
        isNot(contains('Secret')),
      );
      expect(
        props.values.whereType<String>().join('|'),
        isNot(contains('Acme')),
      );
    });

    test('RRA text echoing a price or part of a name is never sent', () async {
      tax.itemResponse = RwApiResponse(
        resultCd: '913',
        resultMsg: 'Price 500 is invalid for Secret',
      );
      await expectLater(register('create'), throwsException);
      final props = analytics.events.single.$2;
      expect(props.containsKey('result_msg'), isFalse);
      expect(props['result_cd'], '913');
      expect(props['result_label'], 'code_value_error');
      final all = props.values.whereType<String>().join('|');
      expect(all, isNot(contains('500')));
      expect(all, isNot(contains('Secret')));
      expect(all, isNot(contains('Haircut')));
    });

    test('an error that is not an RRA answer sends no message text', () {
      RraItemTelemetry.failed(
        operation: 'create',
        stage: RraItemStage.saveItems,
        error: StateError('could not save Haircut'),
      );
      final props = analytics.events.single.$2;
      expect(props.containsKey('result_msg'), isFalse);
      expect(props['error_type'], 'StateError');
    });

    test('a reply with no code is reported as 999, not a cast error', () async {
      tax.itemResponse = RwApiResponse.fromJson(<String, dynamic>{});
      await expectLater(register('create'), throwsException);
      expect(analytics.events.single.$2['result_cd'], '999');
    });

    test('skipped reports carry the reason', () {
      RraItemTelemetry.skipped(operation: 'edit', reason: 'no_ebm_row');
      expect(analytics.events.single.$1, AnalyticsEvents.rraItemSkipped);
      expect(analytics.events.single.$2['reason'], 'no_ebm_row');
    });
  });
}
