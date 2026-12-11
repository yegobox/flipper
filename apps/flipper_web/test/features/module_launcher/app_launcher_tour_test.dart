import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_tour.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _card = Key('app-launcher-tour-card');

/// Like the Books shell: a wide window puts the launcher button in the top
/// bar, a narrow one swaps in a mobile header with it on the left, and the
/// swap happens during layout.
Widget _responsivePage() => Scaffold(
  body: LayoutBuilder(
    builder: (context, constraints) => Align(
      alignment: constraints.maxWidth >= 900
          ? Alignment.topRight
          : Alignment.topLeft,
      child: const Padding(
        padding: EdgeInsets.all(8),
        child: AppLauncherTourTarget(
          child: SizedBox(width: 40, height: 40, child: Icon(Icons.apps)),
        ),
      ),
    ),
  ),
);

Widget _page({bool withTarget = true}) => Scaffold(
  appBar: AppBar(
    actions: [
      if (withTarget)
        const AppLauncherTourTarget(
          child: SizedBox(width: 40, height: 40, child: Icon(Icons.apps)),
        ),
    ],
  ),
  body: const Text('PAGE'),
);

Future<void> _pump(
  WidgetTester tester, {
  bool enabled = true,
  bool withTarget = true,
  bool nativeHost = false,
  Size size = const Size(1600, 1000),
  Widget? page,
}) async {
  Widget tour = AppLauncherTour(
    delay: Duration.zero,
    enabled: enabled,
    child: page ?? _page(withTarget: withTarget),
  );
  if (nativeHost) {
    tour = AppLauncherHost(onOpenLauncher: () {}, child: tour);
  }
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => tour),
      GoRoute(path: '/pos', builder: (_, _) => const Text('POS page')),
    ],
  );
  tester.view.physicalSize = size;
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

/// The spotlight's tap area is the button's rect grown by 6 on each side.
void _expectSpotlightOnButton(WidgetTester tester) {
  final button = tester.getRect(find.byIcon(Icons.apps));
  final hole = tester.getRect(
    find.byKey(const Key('app-launcher-tour-target')),
  );
  expect(hole.center, button.center);
  expect(hole.width, closeTo(button.width + 12, 0.01));
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  // The resize frame, then the frame the re-measure asks for.
  await tester.pump();
  await tester.pump();
}

Future<bool?> _seen() async =>
    (await SharedPreferences.getInstance()).getBool(kAppLauncherTourSeenKey);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a first visit shows the tour; Show me opens the launcher', (
    tester,
  ) async {
    await _pump(tester);

    expect(find.byKey(_card), findsOneWidget);
    expect(find.text('Switch apps here'), findsOneWidget);
    expect(find.byKey(const Key('app-launcher-tour-arrow')), findsOneWidget);
    // Seen as soon as it is shown, so a reload mid-tour does not repeat it.
    expect(await _seen(), isTrue);

    await tester.tap(find.byKey(const Key('app-launcher-tour-show')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(_card), findsNothing);
    expect(find.text('Choose your app'), findsOneWidget);
    expect(await _seen(), isTrue);
  });

  testWidgets('the arrow finishes drawing, then tapping the button opens '
      'the launcher', (tester) async {
    await _pump(tester);
    // Past the 300 ms wait and the 850 ms stroke, so the head is drawn.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byKey(_card), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-launcher-tour-target')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(_card), findsNothing);
    expect(find.text('Choose your app'), findsOneWidget);
    expect(await _seen(), isTrue);
  });

  testWidgets('Skip closes it for good', (tester) async {
    await _pump(tester);

    await tester.tap(find.byKey(const Key('app-launcher-tour-skip')));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(_card), findsNothing);
    expect(find.text('Choose your app'), findsNothing);
    expect(await _seen(), isTrue);
  });

  testWidgets('a tap on the dimmed page closes it like Skip', (tester) async {
    await _pump(tester);

    await tester.tapAt(const Offset(800, 900));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(_card), findsNothing);
    expect(find.text('Choose your app'), findsNothing);
    expect(await _seen(), isTrue);
  });

  testWidgets('with reduced motion the arrow is drawn at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await _pump(tester);

    expect(find.byKey(_card), findsOneWidget);
    expect(find.byKey(const Key('app-launcher-tour-arrow')), findsOneWidget);
  });

  testWidgets('on a phone narrower than the card it still fits', (
    tester,
  ) async {
    await _pump(tester, size: const Size(300, 640));

    expect(tester.takeException(), isNull);
    final card = tester.getRect(find.byKey(_card));
    expect(card.left, greaterThanOrEqualTo(12));
    expect(card.right, lessThanOrEqualTo(288));

    await tester.tap(find.byKey(const Key('app-launcher-tour-skip')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('the spotlight follows the button when the window is resized', (
    tester,
  ) async {
    await _pump(tester);
    _expectSpotlightOnButton(tester);
    final before = tester.getRect(find.byIcon(Icons.apps));

    // Restore down from maximised: the app bar's button moves left.
    await _resize(tester, const Size(1100, 800));
    expect(tester.getRect(find.byIcon(Icons.apps)), isNot(before));
    _expectSpotlightOnButton(tester);

    // And back.
    await _resize(tester, const Size(1600, 1000));
    _expectSpotlightOnButton(tester);
    expect(tester.takeException(), isNull);
    // Let the arrow's start delay run out.
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('it follows the button across a desktop to mobile layout '
      'switch and back', (tester) async {
    await _pump(tester, page: _responsivePage());
    _expectSpotlightOnButton(tester);
    expect(tester.getRect(find.byIcon(Icons.apps)).left, greaterThan(1000));

    // Rotation or a narrow window: the button jumps to the other side.
    await _resize(tester, const Size(500, 900));
    expect(tester.getRect(find.byIcon(Icons.apps)).left, lessThan(100));
    _expectSpotlightOnButton(tester);

    await _resize(tester, const Size(1600, 1000));
    _expectSpotlightOnButton(tester);

    // The hole still opens the launcher where the button now is.
    await tester.tap(find.byKey(const Key('app-launcher-tour-target')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(_card), findsNothing);
    expect(find.text('Choose your app'), findsOneWidget);
  });

  testWidgets('a returning user is not shown it again', (tester) async {
    SharedPreferences.setMockInitialValues({kAppLauncherTourSeenKey: true});
    await _pump(tester);

    expect(find.byKey(_card), findsNothing);
    expect(find.text('PAGE'), findsOneWidget);
  });

  testWidgets('no launcher button on screen: no tour, asked again next time', (
    tester,
  ) async {
    await _pump(tester, withTarget: false);

    expect(find.byKey(_card), findsNothing);
    expect(await _seen(), isNull);
  });

  testWidgets('never inside the native app', (tester) async {
    await _pump(tester, nativeHost: true);

    expect(find.byKey(_card), findsNothing);
    expect(find.text('PAGE'), findsOneWidget);
    expect(await _seen(), isNull);
  });

  testWidgets('off the web (the default in a VM) it does nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: AppLauncherTour(delay: Duration.zero, child: _page()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(_card), findsNothing);
    expect(await _seen(), isNull);
  });

  testWidgets('a target with no tour above it is harmless', (tester) async {
    await tester.pumpWidget(MaterialApp(home: _page()));
    expect(find.byIcon(Icons.apps), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(find.byIcon(Icons.apps), findsNothing);
  });
}
