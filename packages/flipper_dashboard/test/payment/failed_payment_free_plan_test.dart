import 'package:flipper_dashboard/payment/FailedPayment.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/flipper_http_client.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_services/HttpApi.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _MockBox extends Mock implements LocalStorage {}

class _MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockHttp extends Mock implements HttpClientInterface {}

class _MockHttpApi extends Mock implements HttpApiInterface {}

const _businessId = 'biz-1';

const _free = SubscriptionPlanTemplate(
  id: 'tpl-free',
  slug: 'free',
  name: 'Free',
  monthlyPrice: 0,
);
const _mobile = SubscriptionPlanTemplate(
  id: 'tpl-mobile',
  slug: 'mobile',
  name: 'Mobile',
  monthlyPrice: 5000,
);
const _business = SubscriptionPlanTemplate(
  id: 'tpl-business',
  slug: 'business',
  name: 'Business',
  monthlyPrice: 20000,
);

/// What `keep_plans_alive` (Flipper-Database #32) writes for an idle shop.
Plan _freePlan() => Plan(
  id: 'plan-free',
  businessId: _businessId,
  selectedPlan: 'Basic',
  totalPrice: 0,
  paymentMethod: 'FREE',
  rule: 'monthly',
  isYearlyPlan: false,
  additionalDevices: 0,
  phoneNumber: '250788000000',
  nextBillingDate: DateTime(2026, 12, 1),
);

Plan _paidPlan() => Plan(
  id: 'plan-paid',
  businessId: _businessId,
  selectedPlan: 'Business',
  planTemplateId: 'tpl-business',
  totalPrice: 20000,
  paymentMethod: 'MTNMOMO',
  rule: 'monthly',
  isYearlyPlan: false,
  additionalDevices: 0,
  phoneNumber: '250788000000',
  nextBillingDate: DateTime(2026, 12, 1),
);

/// A lapsed free plan reaches the paywall (FailedPaymentRoute). It must ask
/// the shop to choose a paid plan, not offer its own 0 RWF plan.
// flutter test test/payment/failed_payment_free_plan_test.dart
void main() {
  late _MockDatabaseSync db;
  late _MockHttpApi httpApi;

  setUpAll(() {
    registerFallbackValue(Plan());
    registerFallbackValue(_MockHttp());
  });

  Future<void> pumpPaywall(
    WidgetTester tester, {
    required Plan plan,
    required List<SubscriptionPlanTemplate> templates,
    num amountDue = 0,
    DodoHealth health = DodoHealth.unavailable,
  }) async {
    await getIt.reset();
    setDodoHealthOverride(health);
    final box = _MockBox();
    db = _MockDatabaseSync();
    httpApi = _MockHttpApi();
    final strategy = _MockSyncStrategy();
    when(() => strategy.current).thenReturn(db);
    when(() => box.defaultCurrency()).thenReturn('RWF');
    when(() => box.getBusinessId()).thenReturn(_businessId);
    final business = Business(id: _businessId, name: 'Shop', serverId: 1);
    when(() => db.activeBusiness()).thenAnswer((_) async => business);
    when(
      () => db.getBusiness(businessId: any(named: 'businessId')),
    ).thenAnswer((_) async => business);
    when(
      () => db.getSubscriptionPlanCatalog(),
    ).thenAnswer((_) async => SubscriptionPlanCatalog(templates: templates));
    when(
      () => db.getPaymentPlan(
        businessId: any(named: 'businessId'),
        fetchOnline: any(named: 'fetchOnline'),
        preferFresh: any(named: 'preferFresh'),
      ),
    ).thenAnswer((_) async => plan);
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
    ).thenAnswer((_) async => null);
    // data-connector answers "nothing to charge" for a 0 RWF plan.
    when(
      () => httpApi.getPlanAmountDue(
        flipperHttpClient: any(named: 'flipperHttpClient'),
        planId: any(named: 'planId'),
      ),
    ).thenAnswer((_) async => {'totalAmountDue': amountDue});

    getIt
      ..registerSingleton<LocalStorage>(box)
      ..registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy')
      ..registerSingleton<HttpClientInterface>(_MockHttp())
      ..registerSingleton<HttpApiInterface>(httpApi);

    // Debug builds put a "Payment Plan" shortcut in the header's fixed
    // 116px action slot, which overflows in the wide test font. Only that
    // layout warning is dropped; every other error still fails the test.
    final reportError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
        return;
      }
      reportError?.call(details);
    };
    addTearDown(() => FlutterError.onError = reportError);

    tester.view.physicalSize = const Size(1400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: FlipperAppLocalizations.localizationsDelegates,
        supportedLocales: FlipperAppLocalizations.supportedLocales,
        home: const FailedPayment(),
      ),
    );
    // The pulse animation repeats forever, so step time rather than settle.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
    setDodoHealthOverride(null);
    await getIt.reset();
  }

  PaymentPrimaryButton payButton(WidgetTester tester) =>
      tester.widget<PaymentPrimaryButton>(find.byType(PaymentPrimaryButton));

  String? selectedTile(WidgetTester tester) => tester
      .widgetList<PaymentPlanTile>(find.byType(PaymentPlanTile))
      .where((tile) => tile.selected)
      .map((tile) => tile.name)
      .singleOrNull;

  final chooseHint = find.byKey(const Key('failed-payment-choose-plan-hint'));

  testWidgets('a lapsed free plan preselects the first paid plan at its '
      'catalogue price', (tester) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      templates: const [_free, _mobile, _business],
    );

    expect(selectedTile(tester), 'Mobile');
    // The summary names the plan being chosen, at the catalogue price.
    expect(find.text('Basic'), findsNothing);
    expect(find.text('Mobile'), findsWidgets);
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);
    expect(find.text(formatPaymentTotal(0)), findsNothing);
    expect(payButton(tester).onPressed, isNotNull);
    expect(chooseHint, findsNothing);

    await unmount(tester);
  });

  testWidgets('Pay saves the chosen paid plan before charging it', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      templates: const [_free, _mobile, _business],
    );

    await tester.tap(find.byType(PaymentPrimaryButton));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final saved = verify(
      () => db.saveOrUpdatePaymentPlan(
        businessId: _businessId,
        addons: any(named: 'addons'),
        selectedPlan: 'Mobile',
        planTemplateId: 'tpl-mobile',
        additionalDevices: 0,
        isYearlyPlan: false,
        rule: 'monthly',
        totalPrice: 5000,
        paymentMethod: 'MTNMOMO',
        customerCode: any(named: 'customerCode'),
        plan: captureAny(named: 'plan'),
        numberOfPayments: any(named: 'numberOfPayments'),
        flipperHttpClient: any(named: 'flipperHttpClient'),
      ),
    ).captured;
    final effective = saved.first as Plan;
    expect(effective.selectedPlan, 'Mobile');
    expect(effective.totalPrice, 5000);
    expect(effective.paymentMethod, 'MTNMOMO');

    await unmount(tester);
  });

  testWidgets('Pay is disabled with a hint while the total is 0', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan(), templates: const [_free]);

    expect(selectedTile(tester), 'Free');
    expect(payButton(tester).onPressed, isNull);
    expect(chooseHint, findsOneWidget);
    expect(find.text('Choose a plan to continue'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('choosing the free tier disables Pay on the card rail too', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      templates: const [_free, _mobile],
      health: const DodoHealth(
        enabled: true,
        ready: true,
        modesAvailable: ['test', 'live'],
      ),
    );

    await tester.tap(find.text(PaymentRail.card.label));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Pay by card'), findsOneWidget);
    expect(payButton(tester).onPressed, isNotNull);

    await tester.tap(find.text('Free').first);
    await tester.pump(const Duration(milliseconds: 400));

    expect(payButton(tester).onPressed, isNull);
    expect(chooseHint, findsOneWidget);
    verifyNever(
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
    );

    await unmount(tester);
  });

  testWidgets('a lapsed paid plan keeps its saved plan and amount due', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _paidPlan(),
      templates: const [_free, _mobile, _business],
      // Two months in arrears: the server's figure, not the catalogue's.
      amountDue: 40000,
    );

    expect(selectedTile(tester), 'Business');
    expect(find.text(formatPaymentTotal(40000)), findsOneWidget);
    expect(payButton(tester).onPressed, isNotNull);
    expect(chooseHint, findsNothing);

    await unmount(tester);
  });
  testWidgets('a paid plan switched to another tier pays its catalogue price', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _paidPlan(),
      templates: const [_free, _mobile, _business],
      amountDue: 40000,
    );

    await tester.tap(find.text('Mobile').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(selectedTile(tester), 'Mobile');
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);

    await tester.tap(find.byType(PaymentPrimaryButton));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final saved = verify(
      () => db.saveOrUpdatePaymentPlan(
        businessId: _businessId,
        addons: any(named: 'addons'),
        selectedPlan: 'Mobile',
        planTemplateId: 'tpl-mobile',
        additionalDevices: 0,
        isYearlyPlan: false,
        rule: 'monthly',
        totalPrice: 5000,
        paymentMethod: 'MTNMOMO',
        customerCode: any(named: 'customerCode'),
        plan: captureAny(named: 'plan'),
        numberOfPayments: any(named: 'numberOfPayments'),
        flipperHttpClient: any(named: 'flipperHttpClient'),
      ),
    ).captured;
    expect((saved.first as Plan).paymentMethod, 'MTNMOMO');

    await unmount(tester);
  });
}
