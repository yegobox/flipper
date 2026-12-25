import 'dart:async';

import 'package:flipper_dashboard/features/production_output/services/work_order_catalog.dart';
import 'package:flipper_dashboard/features/production_output/widgets/work_order_form.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/work_order_material.dart';

import '../fake_work_order_catalog.dart';

// flutter test test/features/production_output/widgets/work_order_form_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// The form had one item box, and it searched raw materials: production ran on
// a single material, and recording output added stock to it. Now a finished
// product is made from one or more raw materials.

void main() {
  late FakeWorkOrderCatalog catalog;
  late List<Map<String, dynamic>> submitted;

  setUp(() {
    catalog = FakeWorkOrderCatalog();
    submitted = [];
  });

  Future<void> pumpForm(
    WidgetTester tester, {
    Size size = const Size(1280, 1400),
    String? initialVariantId,
    double? initialPlannedQuantity,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [workOrderCatalogProvider.overrideWithValue(catalog)],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: WorkOrderForm(
                initialVariantId: initialVariantId,
                initialVariantName: initialVariantId,
                initialPlannedQuantity: initialPlannedQuantity,
                onSubmit: (data) async => submitted.add(data),
                onCancel: () {},
              ),
            ),
          ),
        ),
      ),
    );
    // A loading recipe animates forever.
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  final productField = find.byKey(const ValueKey('work-order-product'));
  final plannedField = find.byKey(const ValueKey('work-order-planned'));
  final addMaterial = find.byKey(const ValueKey('work-order-add-material'));
  Finder qtyOf(String id) => find.byKey(ValueKey('material-qty-$id'));
  String textOf(WidgetTester tester, Finder field) => tester
      .widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .controller
      .text;

  Future<void> pick(WidgetTester tester, Finder field, String name) async {
    await tester.enterText(field, name.substring(0, 2));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, name));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('work-order-submit'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  List<(String, double)> materialsOf(Map<String, dynamic> data) => [
    for (final m in data['materials'] as List<WorkOrderMaterial>)
      (m.variantId, m.qtyPerUnit),
  ];

  testWidgets('makes a finished product from several raw materials', (
    tester,
  ) async {
    await pumpForm(tester);
    await pick(tester, productField, 'Bread');
    await tester.enterText(plannedField, '10');
    await pick(tester, addMaterial, 'Flour');
    await tester.enterText(qtyOf('Flour'), '5');
    await pick(tester, addMaterial, 'Sugar');
    await tester.enterText(qtyOf('Sugar'), '1');
    await submit(tester);

    expect(catalog.productSearches, isNotEmpty);
    expect(catalog.materialSearches, isNotEmpty);
    expect(submitted.single['variantId'], 'Bread');
    expect(submitted.single['plannedQuantity'], 10.0);
    expect(materialsOf(submitted.single), [('Flour', 0.5), ('Sugar', 0.1)]);
  });

  testWidgets('no raw material, or one without a quantity, is refused', (
    tester,
  ) async {
    await pumpForm(tester);
    await submit(tester);
    expect(find.text('Please select a product'), findsOneWidget);

    await pick(tester, productField, 'Bread');
    await tester.enterText(plannedField, '10');
    await submit(tester);
    expect(find.text('Add at least one raw material'), findsOneWidget);

    await pick(tester, addMaterial, 'Flour');
    expect(find.text('Add at least one raw material'), findsNothing);
    await submit(tester);
    expect(find.text('Required'), findsOneWidget);
    await tester.enterText(qtyOf('Flour'), '0');
    await submit(tester);
    expect(find.text('Invalid quantity'), findsOneWidget);
    expect(submitted, isEmpty);
  });

  testWidgets('a material already added is not offered again', (tester) async {
    await pumpForm(tester);
    await pick(tester, addMaterial, 'Flour');
    await tester.enterText(addMaterial, 'fl');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Flour'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Sugar'), findsOneWidget);
  });

  testWidgets('a recipe fills in, and follows the planned quantity', (
    tester,
  ) async {
    catalog.recipes['Bread'] = [
      (variant: catalogItem('Flour'), qtyPerUnit: 0.5),
      (variant: catalogItem('Sugar'), qtyPerUnit: 0.25),
    ];
    await pumpForm(tester);
    await tester.enterText(plannedField, '10');
    await pick(tester, productField, 'Bread');
    expect(textOf(tester, qtyOf('Flour')), '5');
    expect(textOf(tester, qtyOf('Sugar')), '2.5');

    await tester.enterText(plannedField, '20');
    expect(textOf(tester, qtyOf('Flour')), '10');

    // Changed for this order only: the new amount is what scales from here.
    await tester.enterText(qtyOf('Flour'), '30');
    await tester.enterText(plannedField, '10');
    expect(textOf(tester, qtyOf('Flour')), '15');
    await submit(tester);
    expect(materialsOf(submitted.single), [('Flour', 1.5), ('Sugar', 0.25)]);
  });

  testWidgets('a total typed before the plan survives typing the plan', (
    tester,
  ) async {
    await pumpForm(tester);
    await pick(tester, productField, 'Bread');
    await pick(tester, addMaterial, 'Flour');
    await tester.enterText(qtyOf('Flour'), '5');
    await tester.enterText(plannedField, '1');
    await tester.enterText(plannedField, '10');
    expect(textOf(tester, qtyOf('Flour')), '5');

    // Leaving the plan ties the two together.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.enterText(plannedField, '20');
    expect(textOf(tester, qtyOf('Flour')), '10');
  });

  testWidgets('changing the product swaps its recipe, not added materials', (
    tester,
  ) async {
    catalog.recipes['Bread'] = [(variant: catalogItem('Flour'), qtyPerUnit: 1)];
    await pumpForm(tester);
    await pick(tester, productField, 'Bread');
    await pick(tester, addMaterial, 'Sugar');
    expect(qtyOf('Flour'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(qtyOf('Flour'), findsNothing);
    expect(qtyOf('Sugar'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove Sugar'));
    await tester.pumpAndSettle();
    expect(qtyOf('Sugar'), findsNothing);
  });

  testWidgets('a slow recipe never lands on another product', (tester) async {
    final bread = Completer<List<RecipeLine>>();
    catalog.recipes['Bread'] = bread.future;
    await pumpForm(tester);
    await tester.enterText(productField, 'br');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Bread'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    // Submitting now would leave the recipe out.
    final button = tester.widget<ElevatedButton>(
      find.byKey(const ValueKey('work-order-submit')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);

    bread.complete([(variant: catalogItem('Flour'), qtyPerUnit: 1)]);
    await tester.pumpAndSettle();
    expect(qtyOf('Flour'), findsNothing);
  });

  testWidgets('too little stock warns but does not block', (tester) async {
    catalog.stock = {'Flour': 3};
    await pumpForm(tester);
    await pick(tester, productField, 'Bread');
    await tester.enterText(plannedField, '1');
    await pick(tester, addMaterial, 'Flour');
    expect(find.text('In stock: 3 kg'), findsOneWidget);
    await tester.enterText(qtyOf('Flour'), '4');
    await tester.pump();
    expect(find.text('Not enough: 3 kg in stock'), findsOneWidget);
    await submit(tester);
    expect(submitted, hasLength(1));
  });

  testWidgets('from an order: product, quantity and recipe are filled in', (
    tester,
  ) async {
    catalog.details = catalogItem('Bread', type: '2');
    catalog.recipes['Bread'] = [(variant: catalogItem('Flour'), qtyPerUnit: 2)];
    await pumpForm(
      tester,
      initialVariantId: 'Bread',
      initialPlannedQuantity: 2.5,
    );
    expect(textOf(tester, plannedField), '2.5');
    expect(textOf(tester, qtyOf('Flour')), '5');
  });

  bool canSubmit(WidgetTester tester) =>
      tester
          .widget<ElevatedButton>(
            find.byKey(const ValueKey('work-order-submit')),
          )
          .onPressed !=
      null;

  testWidgets(
    'from an order: nothing is submitted before the recipe is known',
    (tester) async {
      final details = Completer<Variant?>();
      catalog.pendingDetails = details.future;
      catalog.recipes['Bread'] = [
        (variant: catalogItem('Flour'), qtyPerUnit: 2),
      ];
      await pumpForm(
        tester,
        initialVariantId: 'Bread',
        initialPlannedQuantity: 1,
        settle: false,
      );
      expect(canSubmit(tester), isFalse);
      details.complete(catalogItem('Bread', type: '2'));
      await tester.pumpAndSettle();
      expect(canSubmit(tester), isTrue);
      expect(textOf(tester, qtyOf('Flour')), '2');
    },
  );

  testWidgets('from an order: an item that never loads frees the form', (
    tester,
  ) async {
    catalog.pendingDetails = Completer<Variant?>().future;
    await pumpForm(
      tester,
      initialVariantId: 'Bread',
      initialPlannedQuantity: 1,
      settle: false,
    );
    expect(canSubmit(tester), isFalse);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(canSubmit(tester), isTrue);
  });

  testWidgets('from an order: an item that is gone frees the form', (
    tester,
  ) async {
    await pumpForm(
      tester,
      initialVariantId: 'Bread',
      initialPlannedQuantity: 1,
    );
    expect(canSubmit(tester), isTrue);
  });

  testWidgets('picking the same product again drops the first recipe load', (
    tester,
  ) async {
    final first = Completer<List<RecipeLine>>();
    final second = Completer<List<RecipeLine>>();
    Future<void> pickBread() async {
      await tester.enterText(productField, 'br');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Bread'));
      await tester.pump(const Duration(milliseconds: 500));
    }

    await pumpForm(tester);
    catalog.recipes['Bread'] = first.future;
    await pickBread();
    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    catalog.recipes['Bread'] = second.future;
    await pickBread();

    first.complete([(variant: catalogItem('Flour'), qtyPerUnit: 1)]);
    await tester.pump();
    expect(qtyOf('Flour'), findsNothing);
    expect(canSubmit(tester), isFalse);

    second.complete([(variant: catalogItem('Sugar'), qtyPerUnit: 1)]);
    await tester.pumpAndSettle();
    expect(qtyOf('Sugar'), findsOneWidget);
    expect(canSubmit(tester), isTrue);
  });

  testWidgets('a slow stock read does not hold the form', (tester) async {
    catalog.pendingStock = Completer<Map<String, double>>().future;
    catalog.recipes['Bread'] = [(variant: catalogItem('Flour'), qtyPerUnit: 1)];
    await pumpForm(tester);
    await tester.enterText(plannedField, '10');
    await pick(tester, productField, 'Bread');
    expect(canSubmit(tester), isTrue);
    await submit(tester);
    expect(materialsOf(submitted.single), [('Flour', 1.0)]);
  });

  testWidgets('NaN and Infinity are not quantities', (tester) async {
    await pumpForm(tester);
    await pick(tester, productField, 'Bread');
    await pick(tester, addMaterial, 'Flour');
    await tester.enterText(qtyOf('Flour'), '1');
    for (final typed in ['NaN', 'Infinity', '1e999']) {
      await tester.enterText(plannedField, typed);
      await submit(tester);
      expect(find.text('Invalid quantity'), findsOneWidget, reason: typed);
    }
    expect(submitted, isEmpty);
  });

  testWidgets('failed reads leave the form usable', (tester) async {
    catalog.failReads = true;
    await pumpForm(tester, initialVariantId: 'Cake', initialPlannedQuantity: 1);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    await pick(tester, productField, 'Bread');
    await pick(tester, addMaterial, 'Flour');
    await tester.enterText(qtyOf('Flour'), '1,5');
    await submit(tester);
    expect(materialsOf(submitted.single), [('Flour', 1.5)]);
  });

  testWidgets('fits a phone', (tester) async {
    catalog.stock = {'Flour': 3};
    await pumpForm(tester, size: const Size(360, 640));
    await tester.ensureVisible(addMaterial);
    await pick(tester, addMaterial, 'Flour');
    expect(tester.takeException(), isNull);
    expect(qtyOf('Flour'), findsOneWidget);
  });

  testWidgets('a search with no match says what is listed', (tester) async {
    final empty = _EmptyCatalog();
    catalog = empty;
    await pumpForm(tester);
    await tester.enterText(addMaterial, 'zz');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('No raw materials found'), findsOneWidget);
  });
}

class _EmptyCatalog extends FakeWorkOrderCatalog {
  @override
  Future<List<Variant>> searchMaterials(String search) async => [];
}
