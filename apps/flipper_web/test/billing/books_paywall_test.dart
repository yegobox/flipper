import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_web/features/billing/application/books_billing_providers.dart';
import 'package:flipper_web/features/billing/data/books_entitlement.dart';
import 'package:flipper_web/features/billing/data/books_return_url.dart';
import 'package:flipper_web/features/billing/presentation/books_billing_gate.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../helpers/books_billing_fixtures.dart';
import '../helpers/fake_books_payment_rails.dart';
import '../helpers/fake_books_plan_repository.dart';

const _child = Text('BOOKS CONTENT', key: Key('books-content'));
const _subscribeStub = Text('SUBSCRIBE PAGE', key: Key('subscribe-stub'));
const _loginStub = Text('LOGIN PAGE', key: Key('login-stub'));
const _banner = Key('books-billing-banner');

Future<ProviderContainer> _pumpGate(
  WidgetTester tester, {
  required FakeBooksPlanRepository repo,
  int businessTypeId = 1,
  bool isDefault = false,
  Widget child = _child,
}) async {
  final container = ProviderContainer(
    overrides: [
      booksPlanRepositoryProvider.overrideWithValue(repo),
      booksPaymentRailsProvider.overrideWithValue(FakeBooksPaymentRails()),
      // The real restore reads SharedPreferences and the profile; the gate
      // only needs it to have finished.
      selectedBusinessRestoreProvider.overrideWith((ref) async {}),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(repo.dispose);
  container
      .read(selectedBusinessProvider.notifier)
      .set(testBusiness(businessTypeId: businessTypeId, isDefault: isDefault));

  final router = GoRouter(
    initialLocation: '/accounting',
    routes: [
      GoRoute(
        path: '/accounting',
        builder: (_, __) => BooksBillingGate(child: child),
      ),
      GoRoute(path: '/subscribe', builder: (_, __) => _subscribeStub),
      GoRoute(
        path: '/business-selection',
        builder: (_, __) => const Text('SELECT'),
      ),
      GoRoute(
        path: '/login',
        name: AppRoute.login.name,
        builder: (_, __) => _loginStub,
      ),
    ],
  );

  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  group('BooksBillingGate', () {
    testWidgets('a paid business sees Books and no banner', (tester) async {
      await _pumpGate(
        tester,
        repo: FakeBooksPlanRepository(plans: {'biz-1': paidPlan()}),
      );

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(find.byKey(_banner), findsNothing);
    });

    testWidgets('a fresh signup with no plan keeps Books, with a notice', (
      tester,
    ) async {
      await _pumpGate(tester, repo: FakeBooksPlanRepository());

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(find.byKey(_banner), findsOneWidget);
      expect(find.textContaining('Choose a plan to support'), findsOneWidget);
      expect(find.text('Choose a plan'), findsOneWidget);
    });

    testWidgets('an expired plan keeps Books, with a renew notice', (
      tester,
    ) async {
      await _pumpGate(
        tester,
        repo: FakeBooksPlanRepository(
          plans: {
            'biz-1': paidPlan(
              nextBillingDate: DateTime.now().subtract(const Duration(days: 2)),
            ),
          },
        ),
      );

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(find.textContaining('subscription has ended'), findsOneWidget);
      expect(find.text('Renew now'), findsOneWidget);
    });

    testWidgets('a charge in flight says so and still offers a way to pay', (
      tester,
    ) async {
      // A declined or timed-out Mobile Money prompt leaves the row PENDING
      // too, so the banner must not take away the only route to /subscribe.
      await _pumpGate(
        tester,
        repo: FakeBooksPlanRepository(
          plans: {'biz-1': unpaidPlan(paymentStatus: 'PENDING')},
        ),
      );

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(
        find.text(
          'A payment is on its way. This notice clears as soon as Mobile '
          'Money confirms it.',
        ),
        findsOneWidget,
      );
      // Nothing is locked any more, so the notice never talks of unlocking.
      expect(find.textContaining('unlocks'), findsNothing);

      final action = find.byKey(const Key('books-billing-banner-action'));
      expect(action, findsOneWidget);
      expect(find.text('Choose a plan'), findsOneWidget);
      // Brand blue, like every other action.
      expect(
        tester
            .widget<TextButton>(action)
            .style!
            .foregroundColor!
            .resolve(<WidgetState>{}),
        PaymentTokens.blue,
      );

      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('subscribe-stub')), findsOneWidget);
    });

    testWidgets('on a phone the notice wraps instead of overflowing', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: const Scaffold(
            body: BooksBillingBanner(
              access: BooksAccessState(status: BooksAccessStatus.expired),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byKey(_banner)).width, lessThanOrEqualTo(390));
    });

    testWidgets('the banner leads to the paywall', (tester) async {
      await _pumpGate(tester, repo: FakeBooksPlanRepository());

      await tester.tap(find.byKey(const Key('books-billing-banner-action')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('subscribe-stub')), findsOneWidget);
    });

    testWidgets('a payment settled elsewhere clears the banner', (
      tester,
    ) async {
      final repo = FakeBooksPlanRepository(plans: {'biz-1': unpaidPlan()});
      await _pumpGate(tester, repo: repo);
      expect(find.byKey(_banner), findsOneWidget);

      // data-connector settles the row; Supabase realtime delivers it.
      repo.emit('biz-1', paidPlan());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(find.byKey(_banner), findsNothing);
    });

    testWidgets('the page under the banner is never rebuilt from scratch', (
      tester,
    ) async {
      final repo = FakeBooksPlanRepository(plans: {'biz-1': unpaidPlan()});
      var mounts = 0;
      await _pumpGate(
        tester,
        repo: repo,
        child: _MountCounter(onMount: () => mounts++),
      );
      expect(find.byKey(_banner), findsOneWidget);

      repo.emit('biz-1', paidPlan());
      await tester.pumpAndSettle();

      expect(find.byKey(_banner), findsNothing);
      expect(find.text('COUNTED'), findsOneWidget);
      expect(mounts, 1);
    });

    testWidgets('a default Individual business is waived', (tester) async {
      await _pumpGate(
        tester,
        repo: FakeBooksPlanRepository(),
        businessTypeId: 2,
        isDefault: true,
      );

      expect(find.byKey(const Key('books-content')), findsOneWidget);
    });

    testWidgets('a failed read fails open', (tester) async {
      await _pumpGate(
        tester,
        repo: FakeBooksPlanRepository()..fetchError = Exception('offline'),
      );

      expect(find.byKey(const Key('books-content')), findsOneWidget);
      expect(find.byKey(_banner), findsNothing);
    });
  });

  group('booksSubscribeReturnUrl', () {
    test('puts the route after the hash, on the loaded page', () {
      final url = booksSubscribeReturnUrl(
        'plan-1',
        base: Uri.parse('https://books.flipper.rw/index.html#/accounting'),
      );
      expect(
        url,
        'https://books.flipper.rw/index.html#/subscribe?planId=plan-1&rail=card',
      );
    });

    test('a root page keeps a single slash', () {
      final url = booksSubscribeReturnUrl(
        'plan-1',
        base: Uri.parse('http://localhost:8080'),
      );
      expect(url, 'http://localhost:8080/#/subscribe?planId=plan-1&rail=card');
    });

    test('a page with no origin still yields a usable route', () {
      final url = booksSubscribeReturnUrl(
        'plan-1',
        base: Uri.parse('file:///tmp/test.html'),
      );
      expect(url, '/tmp/test.html#/subscribe?planId=plan-1&rail=card');
    });
  });
}

class _MountCounter extends StatefulWidget {
  const _MountCounter({required this.onMount});

  final VoidCallback onMount;

  @override
  State<_MountCounter> createState() => _MountCounterState();
}

class _MountCounterState extends State<_MountCounter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const Text('COUNTED');
}
