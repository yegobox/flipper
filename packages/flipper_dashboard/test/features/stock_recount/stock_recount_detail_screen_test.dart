import 'dart:async';

import 'package:flipper_dashboard/features/stock_recount/stock_recount_detail_screen.dart';
import 'package:flipper_dashboard/features/stock_recount/stock_recount_helpers.dart';
import 'package:flipper_dashboard/features/stock_recount/stock_recount_ui.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/stock_recount.model.dart';
import 'package:supabase_models/brick/models/stock_recount_item.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../bar_mode/bar_real_fonts.dart';

// flutter test test/features/stock_recount/stock_recount_detail_screen_test.dart --dart-define=FLUTTER_TEST_ENV=true

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

const _riceId = '3f0c1d52-8a57-4c9e-9a53-2f1f6d0b7a11';
const _saltId = '9b7e4a60-1c2d-4e8f-b0a1-5d6c7e8f9a22';
const _sugarId = 'c41d7f08-6e3b-4a7d-8b52-0f9e1a2b3c44';

final _rice = Variant(
  id: _riceId,
  name: 'Rice',
  branchId: 'b1',
  sku: 'RIC-00042',
);

/// Saved without a SKU, and with an empty item code.
final _sugar = Variant(
  id: _sugarId,
  name: 'Sugar',
  branchId: 'b1',
  itemCd: '',
  bcd: '6001',
);

StockRecountItem _line(Variant variant) => StockRecountItem(
  id: 'line-${variant.name}',
  recountId: 'r1',
  variantId: variant.id,
  stockId: 'stock-${variant.name}',
  productName: variant.name,
  previousQuantity: 3,
  countedQuantity: 3,
  createdAt: DateTime(2026, 12, 27, 14, 32),
);

void main() {
  late _MockDb db;
  late List<StockRecountItem> lines;

  // Real widths: an overflow in one of these tests is one on a real screen.
  setUpAll(loadBarRealFonts);

  setUp(() async {
    await getIt.reset();
    db = _MockDb();
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    final box = _MockBox();
    when(box.getBranchId).thenReturn('b1');
    getIt.registerSingleton<LocalStorage>(box);

    lines = [
      _line(_rice),
      _line(Variant(id: _saltId, name: 'Salt', branchId: 'b1')),
    ];
    when(
      () => db.getRecount(recountId: 'r1'),
    ).thenAnswer((_) async => StockRecount(id: 'r1', branchId: 'b1'));
    when(
      () => db.getRecountItems(recountId: 'r1'),
    ).thenAnswer((_) async => [...lines]);
    when(
      () => db.addOrUpdateRecountItem(
        recountId: 'r1',
        variantId: _riceId,
        countedQuantity: 4,
      ),
    ).thenAnswer((_) async => lines.first);
    when(
      () => db.variants(branchId: 'b1', name: 'Sug', fetchRemote: true),
    ).thenAnswer((_) async => PagedVariants(variants: [_sugar]));
    when(
      () => db.getStockSummary(branchId: 'b1', variantIds: [_sugarId]),
    ).thenAnswer((_) async => {_sugarId: 5});
    when(() => db.batchGetVariantsByIds(any())).thenAnswer(
      (_) async => {
        _riceId: _rice,
        _saltId: Variant(id: _saltId, name: 'Salt', branchId: 'b1'),
        _sugarId: _sugar,
      },
    );
  });

  tearDown(() async => getIt.reset());

  Future<void> open(
    WidgetTester tester, {
    double width = 1000,
    String language = 'en',
  }) async {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        locale: Locale(language),
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperAppLocalizations.supportedLocales,
        home: const StockRecountActiveScreen(recountId: 'r1'),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Finds sugar and picks it, ready to be added.
  Future<void> pickSugar(WidgetTester tester) async {
    await tester.enterText(
      find.descendant(
        of: find.byType(StockRecountSearchField),
        matching: find.byType(EditableText),
      ),
      'Sug',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sugar'));
    await tester.pumpAndSettle();
  }

  /// Changes the count of the first line, which reloads the lines.
  Future<void> count(WidgetTester tester) async {
    tester
        .widget<StockRecountQtyStepper>(
          find.byType(StockRecountQtyStepper).first,
        )
        .onChanged(4);
    await tester.pumpAndSettle();
  }

  testWidgets('a counted line shows the SKU, never the internal id', (
    tester,
  ) async {
    lines.add(_line(_sugar));
    await open(tester);

    expect(find.text('SKU RIC-00042 · counted 14:32'), findsOneWidget);
    // Sugar goes by its barcode, and salt has no code at all.
    expect(find.text('SKU 6001 · counted 14:32'), findsOneWidget);
    expect(find.text('SKU — · counted 14:32'), findsOneWidget);
    for (final id in [_riceId, _saltId, _sugarId]) {
      expect(find.textContaining(id), findsNothing);
    }
  });

  testWidgets('an item goes by the same code while it is added', (
    tester,
  ) async {
    await open(tester);
    await pickSugar(tester);
    expect(find.text('SKU 6001 · 5 in system'), findsOneWidget);
  });

  for (final language in ['en', 'fr', 'rw', 'sw']) {
    testWidgets('everything fits in $language, on a phone and a computer', (
      tester,
    ) async {
      for (final width in [360.0, 1000.0]) {
        await tester.pumpWidget(const SizedBox());
        await open(tester, width: width, language: language);
        await pickSugar(tester);

        // The name on one line, with the button's label inside the button.
        expect(tester.getSize(find.text('Sugar')).height, lessThan(24));
        final add = find.byType(StockRecountPrimaryButton).first;
        final label = find.descendant(of: add, matching: find.byType(Text));
        final button = tester.getRect(add);
        expect(tester.getRect(label).left, greaterThan(button.left));
        expect(tester.getRect(label).right, lessThan(button.right));
      }
    });
  }

  testWidgets('each item is looked up once, also when it is added later', (
    tester,
  ) async {
    await open(tester);

    lines.add(_line(_sugar));
    await count(tester);
    await count(tester);

    expect(verify(() => db.batchGetVariantsByIds(captureAny())).captured, [
      [_riceId, _saltId],
      [_sugarId],
    ]);
    expect(find.text('SKU RIC-00042 · counted 14:32'), findsOneWidget);
    expect(find.text('SKU 6001 · counted 14:32'), findsOneWidget);
  });

  testWidgets('a slow lookup still ends in the SKU, a failed one is repeated', (
    tester,
  ) async {
    final lookups = <Completer<Map<String, Variant>>>[];
    when(() => db.batchGetVariantsByIds(any())).thenAnswer((_) {
      lookups.add(Completer());
      return lookups.last.future;
    });
    await open(tester);
    expect(find.text('SKU — · counted 14:32'), findsNWidgets(2));

    await count(tester);
    expect(lookups, hasLength(1), reason: 'the first is still running');

    lookups.single.completeError(StateError('store busy'));
    await count(tester);
    expect(lookups, hasLength(2));

    await tester.pump(const Duration(seconds: 30));
    lookups.last.complete({_riceId: _rice});
    await tester.pumpAndSettle();
    expect(find.text('SKU RIC-00042 · counted 14:32'), findsOneWidget);
  });

  testWidgets('the PDF goes without SKUs when the lookup fails or is slow', (
    tester,
  ) async {
    Future<Map<String, String>> skus() =>
        StockRecountExportContext.resolveVariantSkus([...lines, _line(_sugar)]);
    expect(await skus(), {_riceId: 'RIC-00042', _sugarId: '6001'});

    when(
      () => db.batchGetVariantsByIds(any()),
    ).thenThrow(StateError('store busy'));
    expect(await skus(), isEmpty);

    when(
      () => db.batchGetVariantsByIds(any()),
    ).thenAnswer((_) => Completer<Map<String, Variant>>().future);
    Map<String, String>? found;
    unawaited(skus().then((value) => found = value));
    await tester.pump(const Duration(seconds: 7));
    expect(found, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(found, isEmpty);
  });
}
