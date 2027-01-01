import 'dart:async';

import 'package:flipper_dashboard/CompositeVariation.dart';
import 'package:flipper_dashboard/DesktopProductAdd.dart';
import 'package:flipper_dashboard/ToggleButtonWidget.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/category_provider.dart';
import 'package:flipper_models/providers/country_provider.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';

import '../../test_helpers/setup.dart';

// flutter test --no-pub --dart-define=FLUTTER_TEST_ENV=true test/features/product_entry/product_entry_rra_save_test.dart
//
// Decision Q9, through the real product screen: a save RRA did not answer is
// a save. The screen still saves the product row, refreshes the lists and
// closes, with the amber "Saved. RRA is not answering…" note and never the
// red error or the plain success text.

const _amber =
    'Saved. RRA is not answering; Flipper will send it automatically.';

class _MockRouterService extends Mock implements RouterService {}

RraNotAnsweringException _silent() => RraNotAnsweringException(
  step: 'saveItems',
  itemName: 'Mango juice',
  resultMsg: 'no reply',
);

/// The editor's view model with every save faked: [saveError] is what the
/// variant save throws (null: it succeeds).
class _FakeModel extends ScannViewModel {
  _FakeModel({this.saveError});

  final Object? saveError;
  final calls = <String>[];

  @override
  Future<Product?> createProduct({
    required String name,
    required bool createItemCode,
  }) async => null;

  @override
  Future<Product> getProduct({String? productId}) async => Product(
    id: productId!,
    name: 'Mango juice',
    color: '#000000',
    businessId: '1',
    branchId: '1',
  );

  @override
  Future<void> initialize() async {}

  @override
  Future<void> addVariant({
    List<Variant>? variations,
    required String packagingUnit,
    Map<String, String>? rates,
    Map<String, String>? dates,
    double? retailPrice,
    double? supplyPrice,
    bool preserveVariationFields = false,
    required String countryofOrigin,
    required String productName,
    required String selectedProductType,
    String? color,
    Product? product,
    String? propertyTyCd,
    String? roomTypeCd,
    String? ttCatCd,
    required Function(List<Variant> variantions) onCompleteCallback,
    required ScannViewModel model,
    String? categoryId,
  }) async {
    calls.add('addVariant');
    final error = saveError;
    if (error != null) throw error;
  }

  @override
  Future<void> bulkUpdateVariants(
    bool editmode, {
    required String color,
    required String selectedProductType,
    Map<String, String>? rates,
    double? newRetailPrice,
    double? newSupplyPrice,
    Map<String, String>? dates,
    required String productName,
    Function(List<Variant>)? onCompleteCallback,
    String? categoryId,
    String? businessId,
  }) async {
    calls.add('bulkUpdateVariants');
    final error = saveError;
    if (error != null) throw error;
  }

  @override
  Future<Product?> saveProduct({
    required Product mproduct,
    required bool inUpdateProcess,
    required String productName,
    required String color,
  }) async {
    calls.add('saveProduct');
    return mproduct;
  }
}

/// Counts the list refresh a finished save asks for.
class _Refresh extends CombinedNotifier {
  _Refresh(super.ref);
  int calls = 0;
  @override
  void performActions({required String productName, required bool scanMode}) {
    calls++;
  }
}

void main() {
  late TestEnvironment env;
  late _Refresh refresh;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    env = TestEnvironment();
    await env.init();
    registerFallbackValue(Strategy.capella);
    registerFallbackValue(Composite(branchId: '1'));
  });

  tearDownAll(() async {
    ProductEntryScreen.newViewModel = ScannViewModel.new;
    await env.dispose();
  });

  setUp(() {
    env.injectMocks();
    env.stubCommonMethods();
    if (locator.isRegistered<RouterService>()) {
      locator.unregister<RouterService>();
    }
    locator.registerSingleton<RouterService>(_MockRouterService());
    // Opening an edit lists the product's variants.
    when(
      () => env.mockSyncStrategy.getStrategy(any()),
    ).thenReturn(env.mockDbSync);
    when(
      () => env.mockDbSync.variants(
        branchId: any(named: 'branchId'),
        productId: any(named: 'productId'),
        taxTyCds: any(named: 'taxTyCds'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => PagedVariants(
        variants: [
          Variant(
            id: 'v1',
            name: 'Mango juice',
            branchId: '1',
            retailPrice: 500,
            supplyPrice: 300,
          ),
        ],
      ),
    );
  });

  tearDown(() => ProductEntryScreen.newViewModel = ScannViewModel.new);

  /// Opens the phone editor from a launcher and fills it in.
  Future<_FakeModel> openPhoneEditor(
    WidgetTester tester, {
    String? productId,
    Object? saveError,
  }) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final model = _FakeModel(saveError: saveError);
    model.scannedVariants.add(
      Variant(id: 'v1', name: 'Mango juice', branchId: '1', retailPrice: 500),
    );
    ProductEntryScreen.newViewModel = () => model;

    final container = ProviderContainer(
      overrides: [
        refreshProvider.overrideWith((ref) => refresh = _Refresh(ref)),
        categoryProvider.overrideWith(
          (ref) =>
              Stream.value([Category(id: 'c1', name: 'Drinks', branchId: '1')]),
        ),
        countriesProvider.overrideWith((ref) async => const <Country>[]),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(unsavedProductProvider.notifier)
        .emitProduct(
          value: Product(
            id: productId ?? 'p1',
            name: 'Mango juice',
            color: '#000000',
            businessId: '1',
            branchId: '1',
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          // A Scaffold, so a message shown as the editor closes has
          // somewhere to stay.
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProductEntryScreen(productId: productId),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final state = tester.state<ProductEntryScreenState>(
      find.byType(ProductEntryScreen),
    );
    state.productNameController.text = 'Mango juice';
    state.retailPriceController.text = '500';
    state.selectedCategoryId = 'c1';
    await tester.pump();
    return model;
  }

  Future<void> tapSave(WidgetTester tester) async {
    final save = find.text('Save product');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
  }

  testWidgets('a new product RRA did not answer: saved, lists refreshed, '
      'the saved screen with the amber note', (tester) async {
    final model = await openPhoneEditor(tester, saveError: _silent());
    await tapSave(tester);

    expect(model.calls, ['addVariant', 'saveProduct']);
    expect(refresh.calls, 1);
    expect(find.byType(ProductEntryScreen), findsNothing);
    expect(find.text(_amber), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an edit RRA did not answer: closes with the amber note, not '
      'the success text', (tester) async {
    final model = await openPhoneEditor(
      tester,
      productId: 'p1',
      saveError: _silent(),
    );
    await tapSave(tester);

    expect(model.calls, ['bulkUpdateVariants', 'saveProduct']);
    expect(refresh.calls, 1);
    expect(find.byType(ProductEntryScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
    expect(find.text(_amber), findsOneWidget);
    expect(find.text('Product saved successfully!'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an edit that saved: the success text', (tester) async {
    await openPhoneEditor(tester, productId: 'p1');
    await tapSave(tester);

    expect(find.byType(ProductEntryScreen), findsNothing);
    expect(find.text('Product saved successfully!'), findsOneWidget);
    expect(find.text(_amber), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a real failure stays on the screen with the error', (
    tester,
  ) async {
    final model = await openPhoneEditor(
      tester,
      productId: 'p1',
      saveError: RraRegistrationException(
        step: 'saveItems',
        itemName: 'Mango juice',
        resultCd: '910',
        resultMsg: 'bad class',
      ),
    );
    await tapSave(tester);

    expect(model.calls, ['bulkUpdateVariants']);
    expect(find.byType(ProductEntryScreen), findsOneWidget);
    expect(find.text(_amber), findsNothing);
    expect(find.textContaining('bad class'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  /// Opens the desktop combo editor ([productId] set: editing that combo),
  /// fills it in and taps Save.
  Future<(_FakeModel, ProviderContainer)> saveCombo(
    WidgetTester tester, {
    String? productId,
    Object? saveError,
  }) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    when(
      () => env.mockDbSync.saveComposite(composite: any(named: 'composite')),
    ).thenAnswer((_) async {});
    when(
      () => env.mockDbSync.updateProduct(
        productId: any(named: 'productId'),
        branchId: any(named: 'branchId'),
        businessId: any(named: 'businessId'),
        name: any(named: 'name'),
        isComposite: any(named: 'isComposite'),
      ),
    ).thenAnswer((_) async {});

    final model = _FakeModel(saveError: saveError);
    ProductEntryScreen.newViewModel = () => model;
    final container = ProviderContainer(
      overrides: [
        refreshProvider.overrideWith((ref) => refresh = _Refresh(ref)),
        categoryProvider.overrideWith((ref) => Stream.value(const [])),
        countriesProvider.overrideWith((ref) async => const <Country>[]),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(unsavedProductProvider.notifier)
        .emitProduct(
          value: Product(
            id: productId ?? 'p9',
            name: 'Lunch combo',
            color: '#000000',
            businessId: '1',
            branchId: '1',
          ),
        );
    container.read(isCompositeProvider.notifier).state = true;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProductEntryScreen(productId: productId),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    container.read(isCompositeProvider.notifier).state = true;
    container.read(selectedVariantsLocalProvider.notifier).loadComponents([
      VariantState(
        variant: VVariant(
          productName: 'Rice',
          id: 'rice',
          productId: 'p-rice',
          retailPrice: 1000,
          supplyPrice: 600,
        ),
      ),
    ]);
    final state = tester.state<ProductEntryScreenState>(
      find.byType(ProductEntryScreen),
    );
    state.productNameController.text = 'Lunch combo';
    state.retailPriceController.text = '3000';
    state.barCodeController.text = '6001234567890';
    await tester.pumpAndSettle();

    final save = find.text('Save product');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    return (model, container);
  }

  testWidgets('a combo RRA did not answer: saved, closed with the amber '
      'note', (tester) async {
    final (model, container) = await saveCombo(tester, saveError: _silent());

    expect(model.calls, ['addVariant']);
    expect(refresh.calls, 1);
    expect(find.byType(ProductEntryScreen), findsNothing);
    expect(find.text(_amber), findsOneWidget);
    expect(container.read(selectedVariantsLocalProvider), isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an edited combo RRA did not answer: saved, closed with the '
      'amber note, not the red error', (tester) async {
    final (model, container) = await saveCombo(
      tester,
      productId: 'p9',
      saveError: _silent(),
    );

    expect(model.calls, ['bulkUpdateVariants']);
    expect(refresh.calls, 1);
    expect(find.byType(ProductEntryScreen), findsNothing);
    expect(find.text(_amber), findsOneWidget);
    expect(find.textContaining('no reply'), findsNothing);
    expect(container.read(selectedVariantsLocalProvider), isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an edited combo RRA refused: stays open with the error', (
    tester,
  ) async {
    final (model, _) = await saveCombo(
      tester,
      productId: 'p9',
      saveError: RraRegistrationException(
        step: 'saveItems',
        itemName: 'Lunch combo',
        resultCd: '910',
        resultMsg: 'bad class',
      ),
    );

    expect(model.calls, ['bulkUpdateVariants']);
    expect(find.byType(ProductEntryScreen), findsOneWidget);
    expect(find.text(_amber), findsNothing);
    expect(find.textContaining('bad class'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });
}
