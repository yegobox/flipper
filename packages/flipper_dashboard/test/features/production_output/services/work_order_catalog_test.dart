import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/production_output/services/work_order_catalog.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/features/production_output/services/work_order_catalog_test.dart --dart-define=FLUTTER_TEST_ENV=true

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _Services extends BranchServices {
  const _Services(this.box, this.strategy);

  @override
  final LocalStorage box;
  @override
  final DatabaseSyncInterface strategy;
}

Variant _item(String id, {String type = '1', String? stockId}) => Variant(
  id: id,
  name: id,
  branchId: 'b1',
  productId: '$id-p',
  stockId: stockId,
  itemTyCd: type,
);

void main() {
  late _MockDb db;
  late WorkOrderCatalog catalog;
  String? branchId;

  setUp(() {
    db = _MockDb();
    branchId = 'b1';
    catalog = WorkOrderCatalog(
      db: () => db,
      branchId: () => branchId,
      businessId: () => 'biz1',
    );
  });

  test('products are finished goods, materials are raw materials', () async {
    for (final type in ['1', '2']) {
      when(
        () => db.variants(
          name: 'br',
          fetchRemote: true,
          branchId: 'b1',
          page: 0,
          itemsPerPage: 50,
          itemTyCd: type,
        ),
      ).thenAnswer(
        (_) async => PagedVariants(
          variants: [_item('t$type', type: type)],
          totalCount: 1,
        ),
      );
    }
    expect((await catalog.searchProducts(' BR ')).single.id, 't2');
    expect((await catalog.searchMaterials('br')).single.id, 't1');
  });

  test('nothing typed, or no branch, searches nothing', () async {
    expect(await catalog.searchProducts('  '), isEmpty);
    branchId = null;
    expect(await catalog.searchMaterials('br'), isEmpty);
    expect(await catalog.recipe(_item('Bread', type: '2')), isEmpty);
    verifyZeroInteractions(db);
  });

  test('details come from the local store', () async {
    when(
      () => db.getVariant(id: 'v1'),
    ).thenAnswer((_) async => _item('v1', type: '2'));
    expect((await catalog.variant('v1'))?.id, 'v1');
  });

  test(
    'the provider reads the session branch and business each time',
    () async {
      final box = _MockBox();
      String? session;
      when(() => box.getBranchId()).thenAnswer((_) => session);
      when(() => box.getBusinessId()).thenReturn('biz1');
      when(
        () => db.getProduct(id: 'Bread-p', branchId: 'b2', businessId: 'biz1'),
      ).thenAnswer((_) async => null);
      final container = ProviderContainer(
        overrides: [
          branchServicesProvider.overrideWithValue(_Services(box, db)),
        ],
      );
      addTearDown(container.dispose);

      final provided = container.read(workOrderCatalogProvider);
      expect(await provided.recipe(_item('Bread', type: '2')), isEmpty);
      verifyZeroInteractions(db);

      session = 'b2';
      expect(await provided.recipe(_item('Bread', type: '2')), isEmpty);
      verify(
        () => db.getProduct(id: 'Bread-p', branchId: 'b2', businessId: 'biz1'),
      ).called(1);
    },
  );

  group('recipe', () {
    void product({required bool isComposite}) =>
        when(
          () =>
              db.getProduct(id: 'Bread-p', branchId: 'b1', businessId: 'biz1'),
        ).thenAnswer(
          (_) async => Product(
            id: 'Bread-p',
            name: 'Bread',
            color: '#000',
            businessId: 'biz1',
            branchId: 'b1',
            isComposite: isComposite,
          ),
        );

    test(
      'sums repeated components and still lists the ones that are gone',
      () async {
        product(isComposite: true);
        when(() => db.composites(productId: 'Bread-p')).thenAnswer(
          (_) async => [
            Composite(variantId: 'flour', qty: 0.5),
            Composite(variantId: 'flour', qty: 0.25),
            Composite(variantId: 'sugar'),
            Composite(variantId: 'gone', qty: 1),
            Composite(variantId: null, qty: 1),
          ],
        );
        when(
          () => db.batchGetVariantsByIds(['flour', 'sugar', 'gone']),
        ).thenAnswer(
          (_) async => {'flour': _item('flour'), 'sugar': _item('sugar')},
        );
        final recipe = await catalog.recipe(_item('Bread', type: '2'));
        expect(recipe.map((l) => (l.variant.id, l.qtyPerUnit)), [
          ('flour', 0.75),
          ('sugar', 1.0),
          ('gone', 1.0),
        ]);
        expect(recipe.last.variant.name, 'Unknown');
      },
    );

    test('a plain product, or an empty combo, has none', () async {
      product(isComposite: false);
      expect(await catalog.recipe(_item('Bread', type: '2')), isEmpty);
      verifyNever(() => db.composites(productId: any(named: 'productId')));

      product(isComposite: true);
      when(
        () => db.composites(productId: 'Bread-p'),
      ).thenAnswer((_) async => []);
      expect(await catalog.recipe(_item('Bread', type: '2')), isEmpty);
    });
  });

  test('stock on hand skips services and items without a record', () async {
    when(() => db.batchGetStocksByIds(['f-s', 'x-s'])).thenAnswer(
      (_) async => {'f-s': Stock(id: 'f-s', branchId: 'b1', currentStock: 7)},
    );
    expect(
      await catalog.onHand([
        _item('flour', stockId: 'f-s'),
        _item('unread', stockId: 'x-s'),
        _item('oven', type: '3', stockId: 'o-s'),
        _item('none'),
      ]),
      {'flour': 7.0},
    );
    expect(await catalog.onHand([_item('none')]), isEmpty);
  });
}
