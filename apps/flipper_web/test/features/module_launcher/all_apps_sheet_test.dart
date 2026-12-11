import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/all_apps_catalog.dart';
import 'package:flipper_web/features/module_launcher/all_apps_sheet.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

Widget _launcherButton() => Builder(
  builder: (context) => TextButton(
    onPressed: () => AllAppsSheet.open(context),
    child: const Text('open launcher'),
  ),
);

Future<void> _pumpRouter(WidgetTester tester) async {
  final router = GoRouter(
    initialLocation: '/accounting',
    routes: [
      GoRoute(
        path: '/accounting',
        builder: (_, _) => Scaffold(body: _launcherButton()),
      ),
      GoRoute(
        path: '/pos',
        builder: (_, _) => const Scaffold(body: Text('POS page')),
      ),
    ],
  );
  await tester.pumpWidget(
    MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('the web launcher lists only Books and POS', () {
    final tiles = [for (final section in webAllAppsCatalog()) ...section.apps];
    expect([for (final t in tiles) t.label], ['Books', 'POS']);
    expect([for (final t in tiles) t.route], ['/accounting', '/pos']);
  });

  testWidgets('the POS tile opens /pos', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpRouter(tester);

    await tester.tap(find.text('open launcher'));
    await tester.pumpAndSettle();
    // Screen readers get one tappable button named after the app.
    expect(
      tester.getSemantics(find.bySemanticsLabel('POS')),
      containsSemantics(label: 'POS', isButton: true, hasTapAction: true),
    );
    semantics.dispose();
    await tester.tap(find.text('POS'));
    await tester.pumpAndSettle();

    expect(find.text('POS page'), findsOneWidget);
  });

  testWidgets('inside the native app the host launcher opens instead', (
    tester,
  ) async {
    var hostOpened = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: AppLauncherHost(
          onOpenLauncher: () => hostOpened++,
          child: Scaffold(body: _launcherButton()),
        ),
      ),
    );

    await tester.tap(find.text('open launcher'));
    await tester.pumpAndSettle();

    expect(hostOpened, 1);
    expect(find.text('POS'), findsNothing);
  });

  testWidgets('on desktop it is the app switcher, and 2 opens POS', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _pumpRouter(tester);

    await tester.tap(find.text('open launcher'));
    await tester.pumpAndSettle();
    expect(find.text('Choose your app'), findsOneWidget);
    expect(find.text('Books'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pumpAndSettle();
    expect(find.text('POS page'), findsOneWidget);
  });
}
