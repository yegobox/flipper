import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_routing/app.locator.dart' as routing_locator;
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/language_service.dart';
import 'package:flipper_services/product_service.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';

class _MockAppService extends Mock implements AppService {}

class _MockProductService extends Mock implements ProductService {}

class _MockKeyPadService extends Mock implements KeyPadService {}

class _MockSettingsService extends Mock implements SettingsService {}

class _MockLanguage extends Mock implements Language {}

class _MockRouterService extends Mock implements RouterService {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

/// A service (`itemTyCd == "3"`) carries no stock: the product editor must not
/// let a quantity in, whichever way it is typed.
void main() {
  late ScannViewModel model;
  late Variant variant;

  setUp(() async {
    await services_locator.getIt.reset();
    await routing_locator.locator.reset();
    services_locator.getIt
      ..registerSingleton<AppService>(_MockAppService())
      ..registerSingleton<ProductService>(_MockProductService())
      ..registerSingleton<KeyPadService>(_MockKeyPadService())
      ..registerSingleton<SettingsService>(_MockSettingsService())
      ..registerSingleton<Language>(_MockLanguage());
    routing_locator.locator.registerSingleton<RouterService>(
      _MockRouterService(),
    );
    model = ScannViewModel();
    variant = Variant(name: 'Haircut', branchId: 'b1', itemTyCd: '2', qty: 5);
    variant.stock = Stock(
      branchId: 'b1',
      currentStock: 5,
      rsdQty: 5,
      value: 50,
    );
    variant.stockId = variant.stock!.id;
    model.scannedVariants = [variant];
  });

  tearDown(() async {
    await services_locator.getIt.reset();
    await routing_locator.locator.reset();
  });

  test('switching to Service clears stock already typed in', () {
    model.setProductType('3');

    expect(variant.itemTyCd, '3');
    expect(variant.qty, 0);
    expect(variant.rsdQty, 0);
    expect(variant.stock!.currentStock, 0);
    expect(variant.stock!.rsdQty, 0);
    expect(variant.stock!.value, 0);
  });

  test('a service ignores quantity edits', () async {
    model.setProductType('3');

    await model.updateVariantQuantity(variant.id, 7, persistToBackend: false);

    expect(variant.qty, 0);
    expect(variant.stock!.currentStock, 0);
  });

  test('goods keep taking stock', () async {
    model.setProductType('2');

    await model.updateVariantQuantity(variant.id, 7, persistToBackend: false);

    expect(variant.itemTyCd, '2');
    expect(variant.qty, 7);
    expect(variant.stock!.currentStock, 7);
  });

  test('a padded service type is still a service', () {
    model.setProductType(' 3 ');

    expect(variant.qty, 0);
    expect(variant.stock!.currentStock, 0);
    expect(ScannViewModel.isServiceVariant(variant), isTrue);
  });

  group('stockOnRecord', () {
    test('keeps the loaded stock after switching to Service', () {
      model.setScannedVariants([variant]);
      model.setProductType('3');

      expect(variant.stock!.currentStock, 0);
      expect(model.stockOnRecord(variant), 5);
    });

    test('a new, unsaved variant uses the editor quantity', () {
      final fresh = Variant(name: 'Cut', branchId: 'b1', itemTyCd: '2');
      fresh.stock = Stock(branchId: 'b1', currentStock: 3);

      expect(model.stockOnRecord(fresh), 3);
      expect(model.stockOnRecord(Variant(name: 'Empty', branchId: 'b1')), 0);
    });

    test('a variant loaded without a stock row falls back to qty', () {
      final legacy = Variant(name: 'Old', branchId: 'b1', qty: 4);
      model.setScannedVariants([legacy]);

      expect(model.stockOnRecord(legacy), 4);
    });

    test(
      'stock that was never loaded is saved as an absolute, not a delta',
      () async {
        final strategy = _MockSyncStrategy();
        final db = _MockDatabaseSync();
        services_locator.getIt.registerSingleton<SyncStrategy>(
          strategy,
          instanceName: 'strategy',
        );
        when(() => strategy.current).thenReturn(db);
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
        // The variant arrived without its stock row (not hydrated yet); only qty
        // is known. Guessing a baseline from qty (or 0) would turn a real 10,
        // typed 12, into +12.
        final unhydrated = Variant(name: 'Beer', branchId: 'b1', qty: 10);
        unhydrated.stockId = 'stock-1';
        model.setScannedVariants([unhydrated]);

        await model.updateVariantQuantity(
          unhydrated.id,
          12,
          persistToBackend: false,
        );
        await model.flushPendingStockQuantities();

        verify(
          () => db.updateStock(
            stockId: 'stock-1',
            currentStock: 12,
            rsdQty: 12,
            value: any(named: 'value'),
            lastTouched: any(named: 'lastTouched'),
            observedQty: null,
          ),
        ).called(1);
      },
    );

    test('a saved quantity becomes the stock on record', () async {
      final strategy = _MockSyncStrategy();
      final db = _MockDatabaseSync();
      services_locator.getIt.registerSingleton<SyncStrategy>(
        strategy,
        instanceName: 'strategy',
      );
      when(() => strategy.current).thenReturn(db);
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
      model.setScannedVariants([variant]);

      await model.updateVariantQuantity(variant.id, 0, persistToBackend: false);
      expect(model.stockOnRecord(variant), 5, reason: 'not saved yet');

      await model.flushPendingStockQuantities();

      expect(model.stockOnRecord(variant), 0);
      verify(
        () => db.updateStock(
          stockId: variant.stockId!,
          currentStock: 0,
          rsdQty: 0,
          value: any(named: 'value'),
          lastTouched: any(named: 'lastTouched'),
          // The quantity the editor loaded (5): the save is a change from it,
          // so a sale made on another till meanwhile is not erased.
          observedQty: 5,
        ),
      ).called(1);
    });

    test('a padded service type never writes stock', () async {
      final strategy = _MockSyncStrategy();
      final db = _MockDatabaseSync();
      services_locator.getIt.registerSingleton<SyncStrategy>(
        strategy,
        instanceName: 'strategy',
      );
      when(() => strategy.current).thenReturn(db);
      model.setScannedVariants([variant]);
      await model.updateVariantQuantity(variant.id, 2, persistToBackend: false);
      variant.itemTyCd = ' 3 ';

      await model.flushPendingStockQuantities();

      verifyNever(
        () => db.updateStock(
          stockId: any(named: 'stockId'),
          currentStock: any(named: 'currentStock'),
          rsdQty: any(named: 'rsdQty'),
          value: any(named: 'value'),
          lastTouched: any(named: 'lastTouched'),
        ),
      );
      expect(model.stockOnRecord(variant), 5);
    });

    test('loading again forgets the previous product', () {
      model.setScannedVariants([variant]);
      model.setScannedVariants([]);
      variant.stock!.currentStock = 0;

      expect(model.stockOnRecord(variant), 0);
    });
  });
}
