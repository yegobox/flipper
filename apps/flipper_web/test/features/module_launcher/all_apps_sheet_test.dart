import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/all_apps_catalog.dart';
import 'package:flipper_web/features/module_launcher/all_apps_sheet.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flutter/gestures.dart';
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

Future<void> _openDesktop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await _pumpRouter(tester);
  await tester.tap(find.text('open launcher'));
  await tester.pumpAndSettle();
  expect(find.text('Choose your app'), findsOneWidget);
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

  group('desktop app switcher', () {
    testWidgets('lists each app with its line and number', (tester) async {
      await _openDesktop(tester);

      expect(find.text('Books'), findsOneWidget);
      expect(find.text('POS'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      final l10n = await FlipperAppLocalizations.delegate.load(
        const Locale('en'),
      );
      expect(find.text(l10n.appChoiceBooksSubtitle), findsOneWidget);
      expect(find.text(l10n.appChoicePosSubtitle), findsOneWidget);
    });

    testWidgets('arrows move the choice and Enter opens it', (tester) async {
      await _openDesktop(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      // Past the end stays on the last app.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text('POS page'), findsOneWidget);
    });

    testWidgets('Tab moves on, arrow left moves back, Space opens', (
      tester,
    ) async {
      await _openDesktop(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      // A key the switcher does not use changes nothing.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();

      expect(find.text('Choose your app'), findsNothing);
      expect(find.text('open launcher'), findsOneWidget);
    });

    testWidgets('Shift+Tab moves back', (tester) async {
      await _openDesktop(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      // Back on Books: the launcher closes and the page stays.
      expect(find.text('Choose your app'), findsNothing);
      expect(find.text('open launcher'), findsOneWidget);
    });

    testWidgets('in a short window the switcher scrolls instead of clipping', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await _pumpRouter(tester);
      await tester.tap(find.text('open launcher'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final scroll = find.byType(SingleChildScrollView);
      expect(scroll, findsOneWidget);
      await tester.drag(scroll, const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('POS'));
      await tester.pumpAndSettle();
      expect(find.text('POS page'), findsOneWidget);
    });

    testWidgets('the number pad picks an app too', (tester) async {
      await _openDesktop(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.numpad2);
      await tester.pumpAndSettle();

      expect(find.text('POS page'), findsOneWidget);
    });

    testWidgets('Esc closes it', (tester) async {
      await _openDesktop(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('Choose your app'), findsNothing);
      expect(find.text('open launcher'), findsOneWidget);
    });

    testWidgets('the close button closes it', (tester) async {
      await _openDesktop(tester);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Choose your app'), findsNothing);
    });

    testWidgets('a click outside the card closes it', (tester) async {
      await _openDesktop(tester);

      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      expect(find.text('Choose your app'), findsNothing);
    });

    testWidgets('hovering a tile selects it and a click opens it', (
      tester,
    ) async {
      await _openDesktop(tester);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('POS')));
      await tester.pumpAndSettle();
      // Hovering the same tile again changes nothing.
      await mouse.moveTo(
        tester.getCenter(find.text('POS')) + const Offset(4, 0),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text('POS page'), findsOneWidget);
    });

    testWidgets('a click on a tile opens that app', (tester) async {
      await _openDesktop(tester);

      await tester.tap(find.text('POS'));
      await tester.pumpAndSettle();

      expect(find.text('POS page'), findsOneWidget);
    });
  });
}
