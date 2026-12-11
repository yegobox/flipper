import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_tour.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pump(WidgetTester tester) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => AppLauncherTour(
          delay: Duration.zero,
          child: Scaffold(
            appBar: AppBar(
              actions: [
                SizedBox(
                  key: appLauncherTourTargetKey,
                  width: 40,
                  height: 40,
                  child: const Icon(Icons.apps),
                ),
              ],
            ),
            body: const Text('PAGE'),
          ),
        ),
      ),
      GoRoute(path: '/pos', builder: (_, _) => const Text('POS page')),
    ],
  );
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
    ),
  );
  // Prefs are read asynchronously, then the delay timer fires, then it paints.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('a first visit shows the tour; Show me opens the launcher', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester);

    expect(find.byKey(const Key('app-launcher-tour-card')), findsOneWidget);
    expect(find.text('Switch apps here'), findsOneWidget);
    expect(find.byKey(const Key('app-launcher-tour-arrow')), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-launcher-tour-show')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const Key('app-launcher-tour-card')), findsNothing);
    expect(find.text('Choose your app'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kAppLauncherTourSeenKey), isTrue);
  });

  testWidgets('Skip closes it for good', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester);

    await tester.tap(find.byKey(const Key('app-launcher-tour-skip')));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('app-launcher-tour-card')), findsNothing);
    expect(find.text('Choose your app'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kAppLauncherTourSeenKey), isTrue);
  });

  testWidgets('a returning user is not shown it again', (tester) async {
    SharedPreferences.setMockInitialValues({kAppLauncherTourSeenKey: true});
    await _pump(tester);

    expect(find.byKey(const Key('app-launcher-tour-card')), findsNothing);
    expect(find.text('PAGE'), findsOneWidget);
  });
}
