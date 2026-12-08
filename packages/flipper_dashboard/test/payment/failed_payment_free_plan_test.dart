import 'dart:async';
import 'dart:convert';

import 'package:flipper_dashboard/payment/FailedPayment.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/flipper_http_client.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/HttpApi.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _MockBox extends Mock implements LocalStorage {}

class _MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockHttp extends Mock implements HttpClientInterface {}

class _MockHttpApi extends Mock implements HttpApiInterface {}

class _MockRouterService extends Mock implements RouterService {}

const _businessId = 'biz-1';

const _hrOnMobile = SubscriptionPlanAddonTemplate(
  id: 'addon-hr-mobile',
  planTemplateId: 'tpl-mobile',
  slug: 'hr',
  name: 'HR',
  monthlyPrice: 3000,
);
const _hrOnBusiness = SubscriptionPlanAddonTemplate(
  id: 'addon-hr-business',
  planTemplateId: 'tpl-business',
  slug: 'hr',
  name: 'HR',
  monthlyPrice: 10000,
);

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
  addons: [_hrOnMobile],
);
const _business = SubscriptionPlanTemplate(
  id: 'tpl-business',
  slug: 'business',
  name: 'Business',
  monthlyPrice: 20000,
  addons: [_hrOnBusiness],
);
const _catalog = [_free, _mobile, _business];

/// What `keep_plans_alive` (Flipper-Database #32) writes for an idle shop.
Plan _freePlan({String rule = 'monthly'}) => Plan(
  id: 'plan-free',
  businessId: _businessId,
  selectedPlan: 'Basic',
  totalPrice: 0,
  paymentMethod: 'FREE',
  rule: rule,
  isYearlyPlan: rule == 'yearly',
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

/// A legacy paid row with no stored price. Unknown is never free.
Plan _nullPricePlan() => Plan(
  id: 'plan-legacy',
  businessId: _businessId,
  selectedPlan: 'Business',
  planTemplateId: 'tpl-business',
  totalPrice: null,
  paymentMethod: 'MTNMOMO',
  rule: 'monthly',
  isYearlyPlan: false,
  additionalDevices: 0,
  addons: [PlanAddon(planId: 'plan-legacy', addonName: 'HR')],
  phoneNumber: '250788000000',
  nextBillingDate: DateTime(2026, 12, 1),
);

/// A paid Business+HR plan at the price agreed when it was sold, below
/// today's catalogue (30,000).
Plan _paidHrPlan() => Plan(
  id: 'plan-hr',
  businessId: _businessId,
  selectedPlan: 'Business',
  planTemplateId: 'tpl-business',
  totalPrice: 25000,
  paymentMethod: 'MTNMOMO',
  rule: 'monthly',
  isYearlyPlan: false,
  additionalDevices: 0,
  addons: [PlanAddon(planId: 'plan-hr', addonName: 'HR')],
  phoneNumber: '250788000000',
  nextBillingDate: DateTime(2026, 12, 1),
);

/// A lapsed free plan reaches the paywall (FailedPaymentRoute). It must ask
/// the shop to choose a paid plan, not offer its own 0 RWF plan, and the
/// amount shown must be the amount charged.
// flutter test test/payment/failed_payment_free_plan_test.dart
void main() {
  late _MockDatabaseSync db;
  late _MockHttpApi httpApi;
  late _MockHttp http_;

  /// Named arguments of every `saveOrUpdatePaymentPlan` call, in order.
  late List<Map<Symbol, dynamic>> saved;

  /// Every connector POST, as (url, decoded body).
  late List<(Uri, Map<String, dynamic>)> posts;

  /// What the amount-due reads answer, in order.
  late List<Object> dueAnswers;

  /// The screen's live `plans` rows.
  late StreamController<List<Map<String, dynamic>>> planRows;

  setUpAll(() {
    registerFallbackValue(Plan());
    registerFallbackValue(_MockHttp());
    registerFallbackValue(Uri.parse('https://connector.test'));
    registerFallbackValue(FlipperAppRoute());
  });

  /// [catalog] answers `getSubscriptionPlanCatalog`, one call at a time, so a
  /// test can fail the first load and succeed on Retry.
  Future<void> pumpPaywall(
    WidgetTester tester, {
    required Plan plan,
    List<Future<SubscriptionPlanCatalog> Function()>? catalog,

    /// The server's amount due, one answer per read (the screen's load, then
    /// one per Pay tap); the last repeats. An [Exception] fails that read; a
    /// [Future] holds it open until it completes.
    List<Object> amountDue = const [0],
    DodoHealth health = DodoHealth.unavailable,
  }) async {
    await getIt.reset();
    dueAnswers = [...amountDue];
    planRows = StreamController<List<Map<String, dynamic>>>.broadcast();
    Plan.setRowsStreamOverride((_) => planRows.stream);
    saved = [];
    posts = [];
    setDodoHealthOverride(health);
    setPaymentsApiBaseUrlOverride('https://connector.test');
    final box = _MockBox();
    db = _MockDatabaseSync();
    httpApi = _MockHttpApi();
    http_ = _MockHttp();
    setDefaultPaymentsHttpClient(http_);
    final strategy = _MockSyncStrategy();
    when(() => strategy.current).thenReturn(db);
    when(() => box.defaultCurrency()).thenReturn('RWF');
    when(() => box.getBusinessId()).thenReturn(_businessId);
    final business = Business(
      id: _businessId,
      name: 'Shop',
      serverId: 1,
      email: 'shop@example.com',
    );
    when(() => db.activeBusiness()).thenAnswer((_) async => business);
    when(
      () => db.getBusiness(businessId: any(named: 'businessId')),
    ).thenAnswer((_) async => business);
    final answers = [
      ...(catalog ??
          [() async => const SubscriptionPlanCatalog(templates: _catalog)]),
    ];
    when(
      () => db.getSubscriptionPlanCatalog(),
    ).thenAnswer((_) => answers.removeAt(0)());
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
    ).thenAnswer((invocation) async {
      saved.add(invocation.namedArguments);
      return null;
    });
    // A 20% code. 'BOOM' stands for the validation call failing.
    when(
      () => db.validateDiscountCode(
        code: any(named: 'code'),
        planName: any(named: 'planName'),
        amount: any(named: 'amount'),
      ),
    ).thenAnswer((invocation) async {
      if (invocation.namedArguments[#code] == 'BOOM') {
        throw Exception('offline');
      }
      return {
        'is_valid': true,
        'discount_type': 'percentage',
        'discount_value': 20,
      };
    });
    when(
      () => db.calculateDiscount(
        originalPrice: any(named: 'originalPrice'),
        discountType: any(named: 'discountType'),
        discountValue: any(named: 'discountValue'),
      ),
    ).thenAnswer(
      (invocation) =>
          (invocation.namedArguments[#originalPrice] as double) *
          (invocation.namedArguments[#discountValue] as double) /
          100,
    );
    // data-connector answers "nothing to charge" for a 0 RWF plan.
    when(
      () => httpApi.getPlanAmountDue(
        flipperHttpClient: any(named: 'flipperHttpClient'),
        planId: any(named: 'planId'),
      ),
    ).thenAnswer((_) async {
      final answer = dueAnswers.length > 1
          ? dueAnswers.removeAt(0)
          : dueAnswers.first;
      if (answer is Exception) throw answer;
      return {'totalAmountDue': answer is Future<num> ? await answer : answer};
    });
    // Every connector call (MoMo preApprove, Dodo start) is refused, so a
    // payment stops right after the request whose body the test reads.
    when(
      () => http_.post(
        any(),
        headers: any(named: 'headers'),
        body: any(named: 'body'),
        encoding: any(named: 'encoding'),
      ),
    ).thenAnswer((invocation) async {
      posts.add((
        invocation.positionalArguments.first as Uri,
        jsonDecode(invocation.namedArguments[#body] as String)
            as Map<String, dynamic>,
      ));
      return http.Response('{"message":"declined"}', 400);
    });

    getIt
      ..registerSingleton<LocalStorage>(box)
      ..registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy')
      ..registerSingleton<HttpClientInterface>(http_)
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
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
    setDodoHealthOverride(null);
    setDefaultPaymentsHttpClient(null);
    setPaymentsApiBaseUrlOverride(null);
    Plan.setRowsStreamOverride(null);
    await planRows.close();
    await getIt.reset();
  }

  PaymentPrimaryButton payButton(WidgetTester tester) =>
      tester.widget<PaymentPrimaryButton>(find.byType(PaymentPrimaryButton));

  String? selectedTile(WidgetTester tester) => tester
      .widgetList<PaymentPlanTile>(find.byType(PaymentPlanTile))
      .where((tile) => tile.selected)
      .map((tile) => tile.name)
      .singleOrNull;

  Future<void> chooseTier(WidgetTester tester, String name) async {
    tester
        .widgetList<PaymentPlanTile>(find.byType(PaymentPlanTile))
        .singleWhere((tile) => tile.name == name)
        .onTap();
    await settle(tester);
  }

  Future<void> chooseCadence(
    WidgetTester tester,
    BillingCadence cadence,
  ) async {
    tester
        .widget<PaymentCadenceSegment>(find.byType(PaymentCadenceSegment))
        .onChanged(cadence);
    await settle(tester);
  }

  Future<void> enterCode(WidgetTester tester, String code) async {
    tester
        .widget<PaymentDiscountSection>(find.byType(PaymentDiscountSection))
        .onCodeChanged(code);
    await settle(tester);
  }

  Future<void> pay(WidgetTester tester) async {
    await tester.tap(find.byType(PaymentPrimaryButton));
    await settle(tester);
  }

  /// The amounts sent to MTN, read from the preApprove request bodies.
  List<num> momoAmounts() => [
    for (final (url, body) in posts)
      if (url.path.endsWith('/v2/api/preApprove')) body['amount'] as num,
  ];

  /// Every `saveOrUpdatePaymentPlan` call, as name → value.
  List<Map<String, Object?>> saves() => [
    for (final call in saved)
      {
        for (final entry in call.entries)
          entry.key.toString().split('"')[1]: entry.value,
      },
  ];

  final chooseHint = find.byKey(const Key('failed-payment-choose-plan-hint'));
  final noPlans = find.byKey(const Key('failed-payment-no-plans'));
  final retryPlans = find.byKey(const Key('failed-payment-retry-plans'));

  testWidgets('a lapsed free plan preselects the first paid plan at its '
      'catalogue price', (tester) async {
    await pumpPaywall(tester, plan: _freePlan());

    expect(selectedTile(tester), 'Mobile');
    // The summary names the plan being chosen, at the catalogue price.
    expect(find.text('Basic'), findsNothing);
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);
    expect(find.text(formatPaymentTotal(0)), findsNothing);
    expect(payButton(tester).onPressed, isNotNull);
    expect(chooseHint, findsNothing);
    expect(noPlans, findsNothing);

    await unmount(tester);
  });

  testWidgets('Mobile Money saves the chosen plan and charges its price', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());

    await pay(tester);

    final first = saves().first;
    expect(first['selectedPlan'], 'Mobile');
    expect(first['planTemplateId'], 'tpl-mobile');
    expect(first['rule'], 'monthly');
    expect(first['totalPrice'], 5000);
    expect(first['paymentMethod'], 'MTNMOMO');
    final effective = first['plan'] as Plan;
    expect(effective.paymentMethod, 'MTNMOMO');
    expect(effective.addons, isEmpty);
    expect(momoAmounts(), [5000]);

    await unmount(tester);
  });

  testWidgets('a yearly free plan is offered, saved and charged yearly', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan(rule: 'yearly'));

    expect(selectedTile(tester), 'Mobile');
    // 5,000 a month, 12 months, 20% off.
    expect(find.text(formatPaymentTotal(48000)), findsWidgets);

    await pay(tester);

    final first = saves().first;
    expect(first['rule'], 'yearly');
    expect(first['isYearlyPlan'], true);
    expect(first['totalPrice'], 48000);
    expect(momoAmounts(), [48000]);

    await unmount(tester);
  });

  testWidgets('choosing the free tier disables Pay on the card rail too', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      catalog: [
        () async => const SubscriptionPlanCatalog(templates: [_free, _mobile]),
      ],
      health: const DodoHealth(
        enabled: true,
        ready: true,
        modesAvailable: ['test', 'live'],
      ),
    );

    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);
    expect(find.text('Pay by card'), findsOneWidget);
    expect(payButton(tester).onPressed, isNotNull);

    await chooseTier(tester, 'Free');

    expect(payButton(tester).onPressed, isNull);
    expect(chooseHint, findsOneWidget);
    expect(find.text('Choose a plan to continue'), findsOneWidget);
    expect(noPlans, findsNothing);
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

  testWidgets('card pays a free plan with the add-ons chosen on screen', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      health: const DodoHealth(
        enabled: true,
        ready: true,
        modesAvailable: ['test', 'live'],
      ),
    );
    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);

    tester
        .widget<PaymentAddonRow>(find.widgetWithText(PaymentAddonRow, 'HR'))
        .onChanged(true);
    await settle(tester);
    // Mobile 5,000 + HR 3,000.
    expect(find.text(formatPaymentTotal(8000)), findsWidgets);

    await pay(tester);

    final saved = saves();
    // The plan row records the tier, add-on and price before Dodo is asked…
    expect(saved.first['paymentMethod'], PaymentRail.card.wireValue);
    expect(saved.first['selectedPlan'], 'Mobile');
    expect(saved.first['planTemplateId'], 'tpl-mobile');
    expect(saved.first['addons'], ['HR']);
    expect(saved.first['totalPrice'], 8000);
    // …and the card re-save keeps that price.
    expect(saved.last['totalPrice'], 8000);
    expect((saved.last['plan'] as Plan).addons!.map((a) => a.addonName), [
      'HR',
    ]);

    // Dodo is asked for the tier and the add-on, so it bills both.
    final (url, start) = posts.single;
    expect(url.path, '/api/dodo/subscriptions/start');
    expect(start['plan_template_id'], 'tpl-mobile');
    expect(start['selected_plan'], 'Mobile');
    expect(start['addons'], ['HR']);
    expect(start['is_yearly_plan'], false);

    await unmount(tester);
  });

  testWidgets('a lapsed paid plan keeps its saved plan and amount due', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _paidPlan(),
      // Two months in arrears: the server's figure, not the catalogue's.
      amountDue: const [40000],
    );

    expect(selectedTile(tester), 'Business');
    expect(find.text(formatPaymentTotal(40000)), findsOneWidget);
    expect(payButton(tester).onPressed, isNotNull);
    expect(chooseHint, findsNothing);

    await pay(tester);

    // Nothing switched: no plan save first, and MTN is asked for the due.
    expect(saves().first['planTemplateId'], isNull);
    expect(momoAmounts(), [40000]);
    // The arrears are charged once; the row keeps one month's price.
    expect(saves().single['totalPrice'], 20000);

    await unmount(tester);
  });

  testWidgets('a live update of a paid HR plan keeps it as it is: Pay '
      'charges the amount due and keeps its own price', (tester) async {
    await pumpPaywall(tester, plan: _paidHrPlan(), amountDue: const [40000]);
    expect(find.text(formatPaymentTotal(40000)), findsOneWidget);

    // Realtime rows have no add-ons embed.
    planRows.add([
      {
        'id': 'plan-hr',
        'business_id': _businessId,
        'selected_plan': 'Business',
        'plan_template_id': 'tpl-business',
        'total_price': 25000,
        'payment_method': 'MTNMOMO',
        'rule': 'monthly',
        'is_yearly_plan': false,
        'additional_devices': 0,
        'phone_number': '250788000000',
        'next_billing_date': '2026-12-01T00:00:00',
      },
    ]);
    await settle(tester);

    // Not read as a switch to Business+HR at the catalogue's 30,000.
    expect(find.text(formatPaymentTotal(40000)), findsOneWidget);
    expect(find.text(formatPaymentTotal(30000)), findsNothing);

    await pay(tester);

    expect(momoAmounts(), [40000]);
    final saved = saves().single;
    expect(saved['planTemplateId'], isNull);
    expect(saved['totalPrice'], 25000);
    expect((saved['plan'] as Plan).addons!.map((a) => a.addonName), ['HR']);

    await unmount(tester);
  });

  testWidgets('an empty live update or a realtime error leaves the screen '
      'as it is', (tester) async {
    await pumpPaywall(tester, plan: _paidHrPlan(), amountDue: const [40000]);

    planRows.add(const []);
    planRows.addError(Exception('realtime dropped'));
    await settle(tester);

    expect(selectedTile(tester), 'Business');
    expect(find.text(formatPaymentTotal(40000)), findsOneWidget);
    expect(payButton(tester).onPressed, isNotNull);

    await unmount(tester);
  });

  testWidgets('a live update showing the plan paid leaves the paywall', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _paidHrPlan(), amountDue: const [40000]);
    final router = _MockRouterService();
    when(() => router.navigateTo(any())).thenAnswer((_) async => null);
    locator.registerSingleton<RouterService>(router);

    planRows.add([
      {
        'id': 'plan-hr',
        'business_id': _businessId,
        'total_price': 25000,
        'payment_completed_by_user': true,
        'next_billing_date': '2099-01-01T00:00:00',
      },
    ]);
    await settle(tester);

    verify(
      () => router.navigateTo(any(that: isA<FlipperAppRoute>())),
    ).called(1);

    await unmount(tester);
  });

  testWidgets('a paid plan switched to another tier pays its catalogue price', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _paidPlan(),
      // After the switch is saved the server owes one Mobile period.
      amountDue: const [40000, 5000],
    );

    await chooseTier(tester, 'Mobile');
    expect(selectedTile(tester), 'Mobile');
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);

    await pay(tester);

    final first = saves().first;
    expect(first['selectedPlan'], 'Mobile');
    expect(first['planTemplateId'], 'tpl-mobile');
    expect(first['totalPrice'], 5000);
    expect((first['plan'] as Plan).paymentMethod, 'MTNMOMO');
    expect(momoAmounts(), [5000]);

    await unmount(tester);
  });

  testWidgets('a legacy NULL-price Business+HR row keeps Business+HR', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _nullPricePlan());

    expect(selectedTile(tester), 'Business');
    expect(
      tester
          .widget<PaymentAddonRow>(find.widgetWithText(PaymentAddonRow, 'HR'))
          .enabled,
      isTrue,
    );
    // Business 20,000 + HR 10,000, priced from the catalogue.
    expect(find.text(formatPaymentTotal(30000)), findsWidgets);
    expect(payButton(tester).onPressed, isNotNull);

    await pay(tester);

    final first = saves().first;
    expect(first['selectedPlan'], 'Business');
    expect(first['planTemplateId'], 'tpl-business');
    expect(first['addons'], ['HR']);
    expect(first['totalPrice'], 30000);
    expect(momoAmounts(), [30000]);

    await unmount(tester);
  });

  testWidgets('a NULL-price Business+HR row read from Supabase keeps HR', (
    tester,
  ) async {
    // What getPaymentPlan returns when Ditto is not ready or has no plan:
    // the `plans` row with its `addons(*)` embed.
    await pumpPaywall(
      tester,
      plan: Plan.fromSupabaseJson(const {
        'id': 'plan-legacy',
        'business_id': _businessId,
        'selected_plan': 'Business',
        'plan_template_id': 'tpl-business',
        'total_price': null,
        'payment_method': 'MTNMOMO',
        'rule': 'monthly',
        'is_yearly_plan': false,
        'additional_devices': 0,
        'phone_number': '250788000000',
        'addons': [
          {'id': 'addon-1', 'plan_id': 'plan-legacy', 'addon_name': 'HR'},
        ],
      }),
    );

    expect(selectedTile(tester), 'Business');
    expect(find.text(formatPaymentTotal(30000)), findsWidgets);

    await pay(tester);

    final first = saves().first;
    expect(first['planTemplateId'], 'tpl-business');
    expect(first['addons'], ['HR']);
    expect(first['totalPrice'], 30000);
    expect(momoAmounts(), [30000]);

    await unmount(tester);
  });

  testWidgets(
    'a NULL-price row whose tier is unknown gets the first paid one',
    (tester) async {
      await pumpPaywall(
        tester,
        plan: _nullPricePlan()
          ..planTemplateId = 'tpl-retired'
          ..selectedPlan = 'Retired',
      );

      expect(selectedTile(tester), 'Mobile');
      expect(
        tester
            .widget<PaymentAddonRow>(find.widgetWithText(PaymentAddonRow, 'HR'))
            .enabled,
        isFalse,
      );

      await unmount(tester);
    },
  );

  testWidgets('a discount follows a switch to yearly: shown equals charged', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());

    await enterCode(tester, 'SAVE20');
    // Mobile 5,000 less 20%.
    expect(find.text(formatPaymentTotal(4000)), findsOneWidget);

    await chooseCadence(tester, BillingCadence.yearly);
    // Yearly 48,000 less 20% of 48,000: the code is checked again.
    expect(find.text(formatPaymentTotal(38400)), findsOneWidget);
    expect(find.text(formatPaymentTotal(4000)), findsNothing);

    await pay(tester);
    expect(momoAmounts(), [38400]);

    await unmount(tester);
  });

  testWidgets('a discount follows a tier switch: shown equals charged', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());

    await enterCode(tester, 'SAVE20');
    expect(find.text(formatPaymentTotal(4000)), findsOneWidget);

    await chooseTier(tester, 'Business');
    // Business 20,000 less 20% of 20,000.
    expect(find.text(formatPaymentTotal(16000)), findsOneWidget);

    await pay(tester);
    expect(momoAmounts(), [16000]);

    await unmount(tester);
  });

  testWidgets('a code that cannot be checked charges the full price', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());

    await tester.tap(
      find.descendant(
        of: find.byType(PaymentDiscountSection),
        matching: find.byType(PaymentToggleSwitch),
      ),
    );
    await settle(tester);
    await enterCode(tester, 'BOOM');
    expect(find.text('Failed to validate code'), findsOneWidget);
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);

    await enterCode(tester, '');
    expect(find.text('Failed to validate code'), findsNothing);

    await unmount(tester);
  });

  testWidgets('a catalogue that fails to load offers a Retry that recovers', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      catalog: [
        () async => throw Exception('offline'),
        () async => const SubscriptionPlanCatalog(templates: _catalog),
      ],
    );

    expect(payButton(tester).onPressed, isNull);
    expect(noPlans, findsOneWidget);
    expect(
      find.text('Could not load subscription plans. Please try again.'),
      findsOneWidget,
    );
    expect(chooseHint, findsNothing);

    await tester.tap(retryPlans);
    await settle(tester);

    expect(selectedTile(tester), 'Mobile');
    expect(payButton(tester).onPressed, isNotNull);
    expect(noPlans, findsNothing);

    await unmount(tester);
  });

  testWidgets('a catalogue with nothing to pay for offers a Retry', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      catalog: [
        () async => const SubscriptionPlanCatalog(templates: [_free]),
        () async => const SubscriptionPlanCatalog(templates: _catalog),
      ],
    );

    expect(selectedTile(tester), 'Free');
    expect(payButton(tester).onPressed, isNull);
    expect(find.text('No subscription plans are available.'), findsOneWidget);
    expect(retryPlans, findsOneWidget);

    await tester.tap(retryPlans);
    await settle(tester);

    expect(selectedTile(tester), 'Mobile');
    expect(payButton(tester).onPressed, isNotNull);

    await unmount(tester);
  });

  testWidgets('a catalogue arriving after the plan enables Pay then', (
    tester,
  ) async {
    final pending = Completer<SubscriptionPlanCatalog>();
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      catalog: [() => pending.future],
    );

    expect(payButton(tester).onPressed, isNull);
    expect(chooseHint, findsOneWidget);
    expect(noPlans, findsNothing);

    pending.complete(const SubscriptionPlanCatalog(templates: _catalog));
    await settle(tester);

    expect(selectedTile(tester), 'Mobile');
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);
    expect(payButton(tester).onPressed, isNotNull);
    expect(chooseHint, findsNothing);

    await unmount(tester);
  });

  const cardRail = DodoHealth(
    enabled: true,
    ready: true,
    modesAvailable: ['test', 'live'],
  );

  bool dodoStarted() =>
      posts.any((post) => post.$1.path == '/api/dodo/subscriptions/start');

  final amountChanged = find.textContaining('The amount due is now');

  testWidgets('arrears above the total shown: Mobile Money charges nothing '
      'until the new amount is accepted', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      // The row reads as 0 on load; after the save the server prices the
      // lapsed days on top of the period.
      amountDue: const [0, 37000],
    );
    expect(find.text(formatPaymentTotal(30000)), findsWidgets);

    await pay(tester);

    expect(momoAmounts(), isEmpty);
    expect(amountChanged, findsWidgets);
    expect(find.text(formatPaymentTotal(37000)), findsWidgets);
    expect(payButton(tester).onPressed, isNotNull);

    await pay(tester);

    expect(momoAmounts(), [37000]);

    await unmount(tester);
  });

  testWidgets('arrears above the total shown: the card page is not opened '
      'until the new amount is accepted', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 37000],
      health: cardRail,
    );
    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);

    await pay(tester);

    expect(dodoStarted(), isFalse);
    expect(amountChanged, findsWidgets);
    expect(find.text(formatPaymentTotal(37000)), findsWidgets);

    await pay(tester);

    expect(dodoStarted(), isTrue);

    await unmount(tester);
  });

  testWidgets('a plan change after the new amount goes back to its price', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 37000],
    );
    await pay(tester);
    expect(find.text(formatPaymentTotal(37000)), findsWidgets);

    await chooseTier(tester, 'Mobile');

    expect(find.text(formatPaymentTotal(37000)), findsNothing);
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);

    await unmount(tester);
  });

  testWidgets('an amount due equal to the total shown charges on the first '
      'tap', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 30000],
    );

    await pay(tester);

    expect(amountChanged, findsNothing);
    expect(momoAmounts(), [30000]);

    await unmount(tester);
  });

  /// Every `total_price` written, in order.
  List<Object?> savedPrices() => [for (final s in saves()) s['totalPrice']];

  testWidgets('accepted arrears are charged once: Mobile Money keeps the '
      'period price on the plan', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 37000],
    );

    await pay(tester);
    await pay(tester);

    expect(momoAmounts(), [37000]);
    // Both pre-pay saves and the save before the charge: Business + HR, one
    // month. data-connector bills every renewal from this value.
    expect(savedPrices(), [30000, 30000, 30000]);

    await unmount(tester);
  });

  testWidgets('accepted arrears are charged once: card keeps the period '
      'price on the plan', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 37000],
      health: cardRail,
    );
    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);

    await pay(tester);
    await pay(tester);

    expect(dodoStarted(), isTrue);
    expect(savedPrices(), isNotEmpty);
    expect(savedPrices().toSet(), {30000});

    await unmount(tester);
  });

  testWidgets('a discount stays on the period price, as it always has', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());
    await enterCode(tester, 'SAVE20');

    await pay(tester);

    expect(momoAmounts(), [4000]);
    // The switch records the catalogue price; the save before the charge
    // keeps the discounted month (Mobile 5,000 less 20%), not a charge.
    expect(savedPrices(), [5000, 4000]);

    await unmount(tester);
  });

  testWidgets('arrears with a discount: the charge is discounted arrears, the '
      'plan keeps the discounted month', (tester) async {
    await pumpPaywall(
      tester,
      plan: _nullPricePlan(),
      amountDue: const [0, 37000],
    );
    await enterCode(tester, 'SAVE20');
    expect(find.text(formatPaymentTotal(24000)), findsOneWidget);

    await pay(tester);
    // 37,000 less 20%.
    expect(find.text(formatPaymentTotal(29600)), findsOneWidget);
    await pay(tester);

    expect(momoAmounts(), [29600]);
    // 30,000 less 20%, never 29,600.
    expect(savedPrices().last, 24000);

    await unmount(tester);
  });

  testWidgets('a failed amount-due read charges nothing on Mobile Money', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      amountDue: [0, Exception('offline')],
    );

    await pay(tester);

    expect(momoAmounts(), isEmpty);
    expect(
      find.text(
        'Could not confirm the amount due, so nothing was charged. '
        'Check your connection and try again.',
      ),
      findsWidgets,
    );
    expect(payButton(tester).onPressed, isNotNull);

    await unmount(tester);
  });

  testWidgets('a failed amount-due read does not open the card page', (
    tester,
  ) async {
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      amountDue: [0, Exception('offline')],
      health: cardRail,
    );
    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);

    await pay(tester);

    expect(dodoStarted(), isFalse);
    expect(
      find.textContaining('Could not confirm the amount due'),
      findsWidgets,
    );
    expect(payButton(tester).onPressed, isNotNull);

    await unmount(tester);
  });

  testWidgets('Pay waits while a discount is checked against a new total', (
    tester,
  ) async {
    await pumpPaywall(tester, plan: _freePlan());
    await enterCode(tester, 'SAVE20');
    final answer = Completer<Map<String, dynamic>>();
    when(
      () => db.validateDiscountCode(
        code: any(named: 'code'),
        planName: any(named: 'planName'),
        amount: any(named: 'amount'),
      ),
    ).thenAnswer((_) => answer.future);

    await chooseTier(tester, 'Business');

    expect(payButton(tester).onPressed, isNull);

    answer.complete({
      'is_valid': true,
      'discount_type': 'percentage',
      'discount_value': 20,
    });
    await settle(tester);

    expect(payButton(tester).onPressed, isNotNull);
    expect(find.text(formatPaymentTotal(16000)), findsOneWidget);

    await unmount(tester);
  });

  final planChoice = find.byKey(const Key('failed-payment-plan-choice'));

  /// Whether the plan section takes taps now; read as a list so a missing
  /// section fails the assertion rather than the read.
  List<bool> planChoiceLocked(WidgetTester tester) => [
    for (final w in tester.widgetList<IgnorePointer>(planChoice)) w.ignoring,
  ];

  /// Taps Business, yearly and HR: every change the plan section offers.
  Future<void> changeEverything(WidgetTester tester) async {
    await chooseTier(tester, 'Business');
    await chooseCadence(tester, BillingCadence.yearly);
    tester
        .widget<PaymentAddonRow>(find.widgetWithText(PaymentAddonRow, 'HR'))
        .onChanged(true);
    await settle(tester);
  }

  testWidgets('a plan picked while Pay checks the amount due changes nothing: '
      'Mobile Money charges and saves the plan Pay was tapped on', (
    tester,
  ) async {
    final due = Completer<num>();
    await pumpPaywall(tester, plan: _freePlan(), amountDue: [0, due.future]);
    expect(selectedTile(tester), 'Mobile');

    await pay(tester);
    // The switch is saved; Pay now waits on the amount due.
    expect(savedPrices(), [5000]);
    final locked = planChoiceLocked(tester);

    await changeEverything(tester);
    due.complete(5000);
    await settle(tester);

    // Mobile at 5,000, as confirmed: never Mobile at Business's price.
    expect(momoAmounts(), [5000]);
    final charged = saves().last;
    expect((charged['plan'] as Plan).selectedPlan, 'Mobile');
    expect(charged['totalPrice'], 5000);
    expect(savedPrices(), [5000, 5000]);
    expect(selectedTile(tester), 'Mobile');
    expect(find.text(formatPaymentTotal(5000)), findsWidgets);
    expect(locked, [true]);
    // The checkout is over, so the plan can be changed again.
    expect(planChoiceLocked(tester), [false]);

    await unmount(tester);
  });

  testWidgets('a plan picked while Pay checks the amount due changes nothing: '
      'the card page opens for the plan Pay was tapped on', (tester) async {
    final due = Completer<num>();
    await pumpPaywall(
      tester,
      plan: _freePlan(),
      amountDue: [0, due.future],
      health: cardRail,
    );
    await tester.tap(find.text(PaymentRail.card.label));
    await settle(tester);

    await pay(tester);
    final locked = planChoiceLocked(tester);

    await changeEverything(tester);
    due.complete(5000);
    await settle(tester);

    final (_, start) = posts.single;
    expect(start['plan_template_id'], 'tpl-mobile');
    expect(start['selected_plan'], 'Mobile');
    expect(start['addons'], isNull);
    expect(start['is_yearly_plan'], false);
    expect(savedPrices().toSet(), {5000});
    expect(selectedTile(tester), 'Mobile');
    expect(locked, [true]);

    await unmount(tester);
  });
}

/// The pulse animation repeats forever, so step time rather than settle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}
