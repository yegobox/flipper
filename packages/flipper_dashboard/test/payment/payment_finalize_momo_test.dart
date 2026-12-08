import 'dart:async';
import 'dart:convert';

import 'package:flipper_dashboard/payment/PaymentFinalize.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/flipper_http_client.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _MockBox extends Mock implements LocalStorage {}

class _MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockHttp extends Mock implements HttpClientInterface {}

class _MockRouterService extends Mock implements RouterService {}

const _businessId = 'biz-1';

/// A plan chosen on the plan screen and not yet paid: no arrears, so the
/// charge is one period and the row keeps that same amount.
Plan _newPlan() => Plan(
  id: 'plan-new',
  businessId: _businessId,
  selectedPlan: 'Business',
  planTemplateId: 'tpl-business',
  totalPrice: 20000,
  paymentMethod: 'MTNMOMO',
  rule: 'monthly',
  isYearlyPlan: false,
  additionalDevices: 0,
  phoneNumber: '250788000000',
);

// flutter test test/payment/payment_finalize_momo_test.dart
void main() {
  setUpAll(() {
    registerFallbackValue(Plan());
    registerFallbackValue(_MockHttp());
    registerFallbackValue(Uri.parse('https://connector.test'));
    registerFallbackValue(FlipperAppRoute());
  });

  testWidgets('a new plan on Mobile Money charges and saves its price', (
    tester,
  ) async {
    await getIt.reset();
    setDodoHealthOverride(DodoHealth.unavailable);
    setPaymentsApiBaseUrlOverride('https://connector.test');
    final box = _MockBox();
    final db = _MockDatabaseSync();
    final http_ = _MockHttp();
    setDefaultPaymentsHttpClient(http_);
    final strategy = _MockSyncStrategy();
    when(() => strategy.current).thenReturn(db);
    when(() => box.defaultCurrency()).thenReturn('RWF');
    when(() => box.getBusinessId()).thenReturn(_businessId);
    when(() => box.couponCode()).thenReturn(null);
    final business = Business(id: _businessId, name: 'Shop', serverId: 1);
    when(() => db.activeBusiness()).thenAnswer((_) async => business);
    when(
      () => db.getBusiness(businessId: any(named: 'businessId')),
    ).thenAnswer((_) async => business);
    when(
      () => db.getPaymentPlan(
        businessId: any(named: 'businessId'),
        fetchOnline: any(named: 'fetchOnline'),
        preferFresh: any(named: 'preferFresh'),
      ),
    ).thenAnswer((_) async => _newPlan());
    final saved = <double?>[];
    when(
      () => db.saveOrUpdatePaymentPlan(
        businessId: any(named: 'businessId'),
        addons: any(named: 'addons'),
        selectedPlan: any(named: 'selectedPlan'),
        planTemplateId: any(named: 'planTemplateId'),
        additionalDevices: any(named: 'additionalDevices'),
        isYearlyPlan: any(named: 'isYearlyPlan'),
        rule: any(named: 'rule'),
        totalPrice: any(named: 'totalPrice'),
        paymentMethod: any(named: 'paymentMethod'),
        customerCode: any(named: 'customerCode'),
        plan: any(named: 'plan'),
        numberOfPayments: any(named: 'numberOfPayments'),
        flipperHttpClient: any(named: 'flipperHttpClient'),
      ),
    ).thenAnswer((invocation) async {
      saved.add(invocation.namedArguments[#totalPrice] as double?);
      return null;
    });
    // MTN refuses, so the payment stops right after the request it reads.
    final charged = <num>[];
    when(
      () => http_.post(
        any(),
        headers: any(named: 'headers'),
        body: any(named: 'body'),
        encoding: any(named: 'encoding'),
      ),
    ).thenAnswer((invocation) async {
      final url = invocation.positionalArguments.first as Uri;
      final body =
          jsonDecode(invocation.namedArguments[#body] as String)
              as Map<String, dynamic>;
      if (url.path.endsWith('/v2/api/preApprove')) {
        charged.add(body['amount'] as num);
      }
      return http.Response('{"message":"declined"}', 400);
    });
    getIt
      ..registerSingleton<LocalStorage>(box)
      ..registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy')
      ..registerSingleton<HttpClientInterface>(http_);

    final planRows = StreamController<List<Map<String, dynamic>>>.broadcast();
    Plan.setRowsStreamOverride((_) => planRows.stream);

    tester.view.physicalSize = const Size(1400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates:
              FlipperAppLocalizations.localizationsDelegates,
          supportedLocales: FlipperAppLocalizations.supportedLocales,
          home: PaymentFinalize(),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    // A live update of the plan row is shown.
    planRows.add([
      {
        'id': 'plan-new',
        'business_id': _businessId,
        'selected_plan': 'Business',
        'total_price': 25000,
      },
    ]);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('25,000'), findsWidgets);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Complete Payment'));
    await tester.pump(const Duration(seconds: 1));

    expect(charged, [20000]);
    expect(saved, [20000]);

    // An empty update and a realtime error change nothing; a row showing
    // the plan paid leaves the screen.
    final router = _MockRouterService();
    when(() => router.navigateTo(any())).thenAnswer((_) async => null);
    locator.registerSingleton<RouterService>(router);
    planRows.add(const []);
    planRows.addError(Exception('realtime dropped'));
    await tester.pump(const Duration(seconds: 1));
    verifyNever(() => router.navigateTo(any()));

    planRows.add([
      {
        'id': 'plan-new',
        'business_id': _businessId,
        'total_price': 20000,
        'payment_completed_by_user': true,
      },
    ]);
    await tester.pump(const Duration(seconds: 1));
    verify(
      () => router.navigateTo(any(that: isA<FlipperAppRoute>())),
    ).called(1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
    setDodoHealthOverride(null);
    setDefaultPaymentsHttpClient(null);
    setPaymentsApiBaseUrlOverride(null);
    Plan.setRowsStreamOverride(null);
    await planRows.close();
    await getIt.reset();
  });
}
