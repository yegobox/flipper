import 'dart:io';

import 'package:flipper_dashboard/features/incoming_orders/providers/incoming_orders_provider.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/action_row.dart';
import 'package:flipper_dashboard/features/production_output/services/work_order_catalog.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/work_order_material.dart';

import '../../../test_helpers/setup.dart';
import '../../bar_mode/bar_real_fonts.dart';
import '../../production_output/fake_work_order_catalog.dart';

// flutter test test/features/incoming_orders/widgets/action_row_produce_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// "Produce" on a request opens the same form as Production: the order it
// creates must carry the raw materials, or making it uses up nothing.

TransactionItem _line(String id, String name) => TransactionItem(
  id: id,
  ttCatCd: 'TT',
  name: name,
  variantId: name,
  qty: 10,
  price: 100,
  discount: 0,
  prc: 100,
  quantityRequested: 10,
  branchId: '1',
  transactionId: '1',
);

void main() {
  late TestEnvironment env;
  late List<List<WorkOrderMaterial>> created;

  setUpAll(() async {
    // Real glyph widths, so an overflow is a real one. Poppins isn't bundled;
    // Roboto stands in for it.
    await loadBarRealFonts();
    final roboto = File(
      '${Platform.environment['FLUTTER_ROOT'] ?? File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path}'
      '/bin/cache/artifacts/material_fonts/Roboto-Medium.ttf',
    ).readAsBytesSync();
    for (final weight in FontWeight.values) {
      final loader = FontLoader(
        GoogleFonts.poppins(fontWeight: weight).fontFamily!,
      )..addFont(Future.value(ByteData.sublistView(roboto)));
      await loader.load();
    }
    env = TestEnvironment();
    await env.init();
  });
  tearDownAll(() => env.dispose());

  setUp(() {
    env.injectMocks();
    env.stubCommonMethods();
    created = [];
    when(
      () => env.mockSyncStrategy.getStrategy(Strategy.capella),
    ).thenReturn(env.mockDbSync);
    when(() => env.mockBox.getUserId()).thenReturn('u1');
    when(
      () => env.mockDbSync.updateStockRequest(
        stockRequestId: any(named: 'stockRequestId'),
        status: any(named: 'status'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => env.mockDbSync.createWorkOrder(
        branchId: any(named: 'branchId'),
        businessId: any(named: 'businessId'),
        variantId: any(named: 'variantId'),
        variantName: any(named: 'variantName'),
        plannedQuantity: any(named: 'plannedQuantity'),
        targetDate: any(named: 'targetDate'),
        shiftId: any(named: 'shiftId'),
        notes: any(named: 'notes'),
        materials: any(named: 'materials'),
      ),
    ).thenAnswer((inv) async {
      created.add(inv.namedArguments[#materials] as List<WorkOrderMaterial>);
      return null;
    });
  });
  tearDown(() => env.restore());

  Future<void> produce(WidgetTester tester, List<TransactionItem> items) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final catalog = FakeWorkOrderCatalog()
      ..details = catalogItem('Bread', type: '2')
      ..recipes['Bread'] = [(variant: catalogItem('Flour'), qtyPerUnit: 0.5)];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transactionItemsProvider(
            '1',
          ).overrideWithValue(AsyncValue.data(items)),
          sideMenuShowIncomingOrdersProvider.overrideWithValue(true),
          workOrderCatalogProvider.overrideWithValue(catalog),
        ],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: ActionRow(
              request: InventoryRequest(
                id: '1',
                branchId: '1',
                status: 'pending',
                branch: Branch(id: '1', name: 'Main', businessId: '1'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Produce'));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('work-order-submit'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('one line: the order carries its raw materials', (tester) async {
    await produce(tester, [_line('l1', 'Bread')]);
    await submit(tester);
    expect(created.single.single.variantId, 'Flour');
    expect(created.single.single.qtyPerUnit, 0.5);
  });

  testWidgets('several lines: so does each order made from the list', (
    tester,
  ) async {
    await produce(tester, [_line('l1', 'Bread'), _line('l2', 'Cake')]);
    await tester.tap(find.text('Bread'));
    await tester.pumpAndSettle();
    await submit(tester);
    expect(created.single.single.variantId, 'Flour');
  });

  test('the live catalog reads this branch from the local store', () async {
    when(
      () => env.mockDbSync.variants(
        name: 'fl',
        fetchRemote: true,
        branchId: '1',
        page: 0,
        itemsPerPage: 50,
        itemTyCd: '1',
      ),
    ).thenAnswer((_) async => PagedVariants(variants: [], totalCount: 0));
    when(
      () => env.mockDbSync.getProduct(
        id: 'Bread-p',
        branchId: '1',
        businessId: '1',
      ),
    ).thenAnswer((_) async => null);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final catalog = container.read(workOrderCatalogProvider);
    expect(await catalog.searchMaterials('fl'), isEmpty);
    expect(await catalog.recipe(catalogItem('Bread', type: '2')), isEmpty);
  });
}
