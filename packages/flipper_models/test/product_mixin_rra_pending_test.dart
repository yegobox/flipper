import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_not_answering_save.dart';
import 'package:flipper_routing/app.locator.dart' as routing_locator;
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/language_service.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flipper_services/product_service.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test --no-pub test/product_mixin_rra_pending_test.dart
//
// RRA not answering still saved the product: the editor writes the quantities
// typed in the variant sheet and refreshes its lists, then tells the screen,
// which says "Saved. RRA is not answering". Any other error stops as before.

class _MockAppService extends Mock implements AppService {}

class _MockProductService extends Mock implements ProductService {}

class _MockKeyPadService extends Mock implements KeyPadService {}

class _MockSettingsService extends Mock implements SettingsService {}

class _MockLanguage extends Mock implements Language {}

class _MockRouterService extends Mock implements RouterService {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

RraNotAnsweringException _silent() => RraNotAnsweringException(
  step: 'saveItems',
  itemName: 'Soap',
  resultMsg: 'no reply',
);

void main() {
  late ScannViewModel model;
  late _MockDatabaseSync db;
  late Variant soap;

  setUpAll(() => registerFallbackValue(<Variant>[]));

  setUp(() async {
    await services_locator.getIt.reset();
    await routing_locator.locator.reset();
    final strategy = _MockSyncStrategy();
    final box = _MockBox();
    db = _MockDatabaseSync();
    services_locator.getIt
      ..registerSingleton<AppService>(_MockAppService())
      ..registerSingleton<ProductService>(_MockProductService())
      ..registerSingleton<KeyPadService>(_MockKeyPadService())
      ..registerSingleton<SettingsService>(_MockSettingsService())
      ..registerSingleton<Language>(_MockLanguage())
      ..registerSingleton<LocalStorage>(box)
      ..registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    routing_locator.locator.registerSingleton<RouterService>(
      _MockRouterService(),
    );
    when(() => strategy.current).thenReturn(db);
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz1');
    when(() => box.bhfId()).thenAnswer((_) async => '00');
    when(() => box.tin()).thenReturn(123456789);
    when(
      () => db.getBusiness(businessId: any(named: 'businessId')),
    ).thenAnswer((_) async => null);
    when(
      () => db.category(id: any(named: 'id')),
    ).thenAnswer((_) async => Category(id: 'cat1', name: 'Soaps'));
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => null);
    when(
      () => db.itemCode(
        countryCode: any(named: 'countryCode'),
        productType: any(named: 'productType'),
        branchId: any(named: 'branchId'),
        packagingUnit: any(named: 'packagingUnit'),
        quantityUnit: any(named: 'quantityUnit'),
      ),
    ).thenAnswer((_) async => 'RW2NTCT0000001');
    when(
      () => db.updateStock(
        stockId: any(named: 'stockId'),
        currentStock: any(named: 'currentStock'),
        rsdQty: any(named: 'rsdQty'),
        value: any(named: 'value'),
        lastTouched: any(named: 'lastTouched'),
        observedQty: any(named: 'observedQty'),
      ),
    ).thenAnswer((_) async {});

    model = ScannViewModel();
    soap = Variant(
      name: 'Soap',
      branchId: 'b1',
      itemTyCd: '2',
      taxTyCd: 'B',
      sku: 'SOA-00001',
      itemCd: 'RW2NTCT0000009',
      tin: 123456789,
    );
    soap.stock = Stock(branchId: 'b1', currentStock: 0, rsdQty: 0);
    soap.stockId = soap.stock!.id;
    model.setScannedVariants([soap]);
  });

  tearDown(() async {
    await services_locator.getIt.reset();
    await routing_locator.locator.reset();
  });

  void addVariantAnswers(Object error) {
    when(
      () => db.addVariant(
        variations: any(named: 'variations'),
        branchId: any(named: 'branchId'),
        skipRRaCall: any(named: 'skipRRaCall'),
        operation: any(named: 'operation'),
      ),
    ).thenThrow(error);
  }

  void verifyQuantitySaved() {
    verify(
      () => db.updateStock(
        stockId: soap.stockId!,
        currentStock: 6,
        rsdQty: 6,
        value: any(named: 'value'),
        lastTouched: any(named: 'lastTouched'),
        observedQty: any(named: 'observedQty'),
      ),
    ).called(1);
  }

  group('new product (ProductMixin.addVariant)', () {
    Future<void> save(void Function(List<Variant>) onComplete) =>
        model.addVariant(
          model: model,
          variations: model.scannedVariants,
          packagingUnit: 'NT',
          productName: 'Soap',
          selectedProductType: '2',
          countryofOrigin: 'RW',
          retailPrice: 500,
          supplyPrice: 300,
          categoryId: 'cat1',
          product: Product(
            name: 'Soap',
            color: '#000000',
            businessId: 'biz1',
            branchId: 'b1',
          ),
          onCompleteCallback: onComplete,
        );

    test(
      'RRA silent: quantities and lists still saved, then it says so',
      () async {
        addVariantAnswers(_silent());
        await model.updateVariantQuantity(soap.id, 6, persistToBackend: false);
        List<Variant>? completed;

        await expectLater(
          save((v) => completed = v),
          throwsA(isA<RraNotAnsweringException>()),
        );

        expect(completed, hasLength(1));
        verifyQuantitySaved();
      },
    );

    test('each variant is saved on its own: one silence and one refusal '
        'fail with the refusal', () async {
      final shampoo = Variant(
        name: 'Shampoo',
        branchId: 'b1',
        itemTyCd: '2',
        taxTyCd: 'B',
        sku: 'SOA-00002',
        itemCd: 'RW2NTCT0000010',
        tin: 123456789,
      );
      model.setScannedVariants([soap, shampoo]);
      final saved = <List<String>>[];
      when(
        () => db.addVariant(
          variations: any(named: 'variations'),
          branchId: any(named: 'branchId'),
          skipRRaCall: any(named: 'skipRRaCall'),
          operation: any(named: 'operation'),
        ),
      ).thenAnswer((inv) async {
        final variations =
            inv.namedArguments[#variations] as List<Variant>;
        saved.add([for (final v in variations) v.sku!]);
        // Soap goes silent first; Shampoo is refused after it.
        if (variations.single.sku == 'SOA-00001') throw _silent();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        throw RraRegistrationException(
          step: 'saveItems',
          itemName: 'Shampoo',
          resultCd: '910',
          resultMsg: 'bad class',
        );
      });
      var completed = false;

      await expectLater(
        save((_) => completed = true),
        throwsA(
          isA<RraRegistrationException>().having(
            (e) => e,
            'not the silence',
            isNot(isA<RraNotAnsweringException>()),
          ),
        ),
      );

      expect(saved, [
        ['SOA-00001'],
        ['SOA-00002'],
      ]);
      expect(completed, isFalse);
    });

    test('any other error stops before the callback, as before', () async {
      addVariantAnswers(StateError('disk full'));
      await model.updateVariantQuantity(soap.id, 6, persistToBackend: false);
      var completed = false;

      await expectLater(save((_) => completed = true), throwsStateError);

      expect(completed, isFalse);
      verifyNever(
        () => db.updateStock(
          stockId: any(named: 'stockId'),
          currentStock: any(named: 'currentStock'),
          rsdQty: any(named: 'rsdQty'),
          value: any(named: 'value'),
          lastTouched: any(named: 'lastTouched'),
          observedQty: any(named: 'observedQty'),
        ),
      );
    });
  });

  group('edit (ScannViewModel.bulkUpdateVariants)', () {
    Future<void> save(void Function(List<Variant>) onComplete) =>
        model.bulkUpdateVariants(
          true,
          color: '#000000',
          selectedProductType: '2',
          productName: 'Soap',
          categoryId: 'cat1',
          businessId: 'biz1',
          onCompleteCallback: onComplete,
        );

    test(
      'RRA silent: every variant saved, quantities too, then it says so',
      () async {
        final shampoo = Variant(
          name: 'Shampoo',
          branchId: 'b1',
          itemTyCd: '2',
          taxTyCd: 'B',
          sku: 'SOA-00002',
          itemCd: 'RW2NTCT0000010',
          tin: 123456789,
        );
        model.setScannedVariants([soap, shampoo]);
        addVariantAnswers(_silent());
        await model.updateVariantQuantity(soap.id, 6, persistToBackend: false);
        List<Variant>? completed;

        await expectLater(
          save((v) => completed = v),
          throwsA(isA<RraNotAnsweringException>()),
        );

        // The first variant's silence does not skip the second one.
        verify(
          () => db.addVariant(
            variations: any(named: 'variations'),
            branchId: 'b1',
            skipRRaCall: false,
            operation: 'edit',
          ),
        ).called(2);
        expect(completed, hasLength(2));
        verifyQuantitySaved();
      },
    );

    test('any other error stops before the callback, as before', () async {
      addVariantAnswers(StateError('disk full'));
      var completed = false;

      await expectLater(save((_) => completed = true), throwsStateError);

      expect(completed, isFalse);
    });
  });

  group('rraNotAnsweringOf', () {
    test(
      'null on success; the silence with its stack; others rethrown',
      () async {
        expect(await rraNotAnsweringOf(() async {}), isNull);

        final error = _silent();
        final stack = StackTrace.fromString('#0 saveItems');
        final silence = await rraNotAnsweringOf(
          () => Future.error(error, stack),
        );
        expect(silence!.error, same(error));
        expect(silence.stackTrace, same(stack));

        await expectLater(
          rraNotAnsweringOf(() => throw StateError('x')),
          throwsStateError,
        );
      },
    );

    test('rraNotAnsweringOfEach: every save runs; a real failure wins over '
        'a silence that came first', () async {
      final ran = <int>[];
      expect(
        await rraNotAnsweringOfEach([1, 2], (int i) async => ran.add(i)),
        isNull,
      );
      expect(ran, [1, 2]);

      ran.clear();
      await expectLater(
        rraNotAnsweringOfEach([1, 2, 3], (int i) async {
          ran.add(i);
          if (i == 1) throw _silent();
          await Future<void>.delayed(const Duration(milliseconds: 5));
          if (i == 2) throw StateError('refused');
        }),
        throwsStateError,
      );
      expect(ran, [1, 2, 3]);

      final first = _silent();
      final silence = await rraNotAnsweringOfEach([1, 2], (int i) async {
        throw i == 1 ? first : _silent();
      });
      expect(silence!.error, same(first));
    });

    test('rethrowRraSilence throws it again with its stack, or nothing', () {
      rethrowRraSilence(null);

      final error = _silent();
      final stack = StackTrace.fromString('#0 saveItems');
      try {
        rethrowRraSilence((error: error, stackTrace: stack));
        fail('should throw');
      } on RraNotAnsweringException catch (e, s) {
        expect(e, same(error));
        expect(s.toString(), stack.toString());
      }
    });
  });
}
