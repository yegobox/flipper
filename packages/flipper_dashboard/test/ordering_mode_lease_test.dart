// Leaving the ordering screen by any route must take the POS out of ordering
// mode. Only "Done shopping? → Yes" used to clear `isOrdering`, so the back
// arrow left QuickSellingView showing Delivery Date / Delivery Note and the
// (empty) purchase cart.
//
// Run from `flipper/packages/flipper_dashboard`:
//   flutter test test/ordering_mode_lease_test.dart --dart-define=FLUTTER_TEST_ENV=true

import 'package:flipper_dashboard/ordering/ordering_mode_lease.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';

import 'test_helpers/setup.dart';

class _OrderingScreen extends HookConsumerWidget {
  const _OrderingScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    useOrderingModeLease(ref);
    return const Text('ordering');
  }
}

void main() {
  late TestEnvironment env;
  var ordering = false;

  setUpAll(() async {
    env = TestEnvironment();
    await env.init();
  });

  tearDownAll(() async {
    await env.dispose();
  });

  setUp(() {
    env.injectMocks();
    env.stubCommonMethods();
    ordering = true;
    when(() => env.mockBox.isOrdering()).thenAnswer((_) => ordering);
    when(
      () => env.mockBox.writeBool(
        key: 'isOrdering',
        value: any(named: 'value'),
      ),
    ).thenAnswer((inv) async {
      ordering = inv.namedArguments[#value] as bool;
    });
  });

  tearDown(() {
    env.restore();
  });

  Future<ProviderContainer> pumpPos(WidgetTester tester, Widget home) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(posCartIsExpenseProvider.notifier).state = true;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: home),
      ),
    );
    return container;
  }

  testWidgets('the back arrow leaves ordering mode', (tester) async {
    final container = await pumpPos(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const _OrderingScreen()),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('ordering'), findsOneWidget);
    expect(ordering, isTrue, reason: 'still ordering while the screen is up');

    // A plain pop, as RouterService.back() and the desktop back button do.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    expect(find.text('ordering'), findsNothing);
    expect(ordering, isFalse);
    expect(container.read(posCartIsExpenseProvider), isFalse);
    expect(liveOrderingScreensForTest, 0);
  });

  testWidgets('a replace keeps ordering until the last screen goes', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(navigatorKey: nav, home: const _OrderingScreen()),
      ),
    );

    nav.currentState!.pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const _OrderingScreen()),
    );
    await tester.pumpAndSettle();
    expect(ordering, isTrue, reason: 'another ordering screen is mounted');

    nav.currentState!.pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const Text('pos')),
    );
    await tester.pumpAndSettle();
    expect(ordering, isFalse);
    expect(liveOrderingScreensForTest, 0);
  });

  test('leaveOrderingMode is a no-op when ordering is already off', () {
    ordering = false;
    // The box mock is shared across tests; only count this test's calls.
    clearInteractions(env.mockBox);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    leaveOrderingMode(container);
    verifyNever(
      () => env.mockBox.writeBool(
        key: 'isOrdering',
        value: any(named: 'value'),
      ),
    );
  });
}
