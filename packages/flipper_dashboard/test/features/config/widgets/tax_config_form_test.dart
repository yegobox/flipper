import 'package:flipper_dashboard/features/config/widgets/tax_config_form.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mocktail/mocktail.dart';

import '../../../test_helpers/setup.dart';

// flutter test test/features/config/widgets/tax_config_form_test.dart
//
// The cached `vatEnabled` flag is one global key, trusted for a branch only
// when it was stored with that branch's id (#1052). The form writes it on
// load and on save, so both must write the branch id too.
void main() {
  late TestEnvironment env;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    env = TestEnvironment();
    await env.init();
  });

  tearDownAll(() async {
    await env.dispose();
  });

  setUp(() {
    env.injectMocks();
    env.stubCommonMethods();
    clearInteractions(env.mockDbSync);
    clearInteractions(env.mockBox);
    when(() => env.mockBox.mrc()).thenReturn(null);
    when(
      () => env.mockBox.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => env.mockBox.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => env.mockDbSync.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => Ebm(
        mrc: 'WIS00253379',
        bhfId: '01',
        tinNumber: 108754813,
        dvcSrlNo: '1351571294',
        userId: 'u1',
        taxServerUrl: 'https://vsdc.example.test/',
        businessId: '1',
        branchId: '1',
        vatEnabled: true,
      ),
    );
    when(
      () => env.mockDbSync.saveEbm(
        branchId: any(named: 'branchId'),
        severUrl: any(named: 'severUrl'),
        bhFId: any(named: 'bhFId'),
        vatEnabled: any(named: 'vatEnabled'),
        tourismTaxEnabled: any(named: 'tourismTaxEnabled'),
        mrc: any(named: 'mrc'),
        dataConnectorUrl: any(named: 'dataConnectorUrl'),
      ),
    ).thenAnswer((_) async => true);
  });

  // The app version spinner at the bottom never stops in a test, so
  // pumpAndSettle would time out: pump a bounded number of frames instead.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpForm(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ebmVatEnabledProvider.overrideWith((ref) async => true)],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: TaxConfigForm()),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('load caches the row\'s VAT flag with its branch', (
    tester,
  ) async {
    await pumpForm(tester);

    verify(
      () => env.mockBox.writeBool(key: 'vatEnabled', value: true),
    ).called(1);
    verify(
      () => env.mockBox.writeString(key: vatEnabledBranchIdKey, value: '1'),
    ).called(1);
  });

  testWidgets('save caches the VAT flag with the branch it saved', (
    tester,
  ) async {
    await pumpForm(tester);
    clearInteractions(env.mockBox);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'WIS00253379'),
      'WIS00253370',
    );
    await tester.pump();
    final save = find.text('Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);

    verify(
      () => env.mockDbSync.saveEbm(
        branchId: '1',
        severUrl: any(named: 'severUrl'),
        bhFId: any(named: 'bhFId'),
        vatEnabled: true,
        tourismTaxEnabled: any(named: 'tourismTaxEnabled'),
        mrc: 'WIS00253370',
        dataConnectorUrl: any(named: 'dataConnectorUrl'),
      ),
    ).called(1);
    verify(
      () => env.mockBox.writeBool(key: 'vatEnabled', value: true),
    ).called(1);
    verify(
      () => env.mockBox.writeString(key: vatEnabledBranchIdKey, value: '1'),
    ).called(1);
  });
}
