import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_web/features/apps/app_downloads_fab.dart';
import 'package:flipper_web/features/apps/app_store_links.dart';
import 'package:flipper_web/features/apps/atlas_downloads.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Reads fine, but every write fails (a full or locked prefs store).
class _ReadOnlyStore extends SharedPreferencesStorePlatform {
  @override
  Future<Map<String, Object>> getAll() async => {};

  @override
  Future<bool> clear() async => throw StateError('read only');

  @override
  Future<bool> remove(String key) async => throw StateError('read only');

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      throw StateError('read only');
}

const _pill = Key('app-downloads-fab');
const _panel = Key('app-downloads-panel');

void main() {
  late List<Uri> opened;

  setUp(() {
    opened = [];
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  /// The FAB around a page at `/`, with `/apps` behind it.
  Future<void> pumpFab(
    WidgetTester tester, {
    bool enabled = true,
    TargetPlatform? platform = TargetPlatform.windows,
    bool withOnOpen = true,
    Size size = const Size(1440, 900),
    Widget Function(Widget fab)? wrap,
    Locale? locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) {
            final fab = AppDownloadsFab(
              enabled: enabled,
              platform: platform,
              onOpen: withOnOpen ? opened.add : null,
              hideFor: const Duration(days: 3),
              child: const Scaffold(body: Text('page')),
            );
            return wrap == null ? fab : wrap(fab);
          },
        ),
        GoRoute(path: '/apps', builder: (_, _) => const Text('apps page')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        locale: locale,
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      ),
    );
    // Let the stored preference load.
    await tester.pumpAndSettle();
  }

  Future<void> openPanel(WidgetTester tester) async {
    await tester.tap(find.byKey(_pill));
    await tester.pumpAndSettle();
    expect(find.byKey(_panel), findsOneWidget);
  }

  double bottomOf(WidgetTester tester) => tester
      .widget<Positioned>(
        find.ancestor(of: find.byKey(_pill), matching: find.byType(Positioned)),
      )
      .bottom!;

  testWidgets('shows the pill over the page and opens the downloads', (
    tester,
  ) async {
    await pumpFab(tester);

    expect(find.text('page'), findsOneWidget);
    expect(find.text('Get the apps'), findsOneWidget);
    expect(find.byKey(_panel), findsNothing);

    await openPanel(tester);
    expect(find.byKey(_pill), findsNothing);
    expect(find.text('Flipper on every device'), findsOneWidget);
    expect(find.text('Computer app'), findsOneWidget);
    expect(find.text('Windows'), findsOneWidget);
    expect(find.text('Android app'), findsOneWidget);
    expect(find.text('Google Play'), findsOneWidget);
    expect(find.text('iPhone app'), findsOneWidget);
    expect(find.text('App Store'), findsOneWidget);

    // Close goes back to the pill.
    await tester.tap(find.byKey(const Key('app-downloads-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(_panel), findsNothing);
    expect(find.byKey(_pill), findsOneWidget);
  });

  testWidgets('longer translations fit the card', (tester) async {
    await pumpFab(tester, locale: const Locale('fr'));
    await openPanel(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Voir tous les téléchargements'), findsOneWidget);
    expect(find.text("Masquer pour l'instant"), findsOneWidget);
  });

  testWidgets('on a short window the card scrolls and close stays in reach', (
    tester,
  ) async {
    // Narrow, so the 88 px offset applies: 280 - 88 - 16 leaves 176 px.
    await pumpFab(tester, size: const Size(568, 280));
    await openPanel(tester);

    expect(tester.takeException(), isNull);
    final panel = tester.getRect(find.byKey(_panel));
    expect(panel.top, greaterThanOrEqualTo(16));
    expect(panel.bottom, 280 - 88);

    final close = find.byKey(const Key('app-downloads-close'));
    expect(close.hitTestable(), findsOneWidget);
    expect(
      const Rect.fromLTWH(0, 0, 568, 280).contains(tester.getCenter(close)),
      isTrue,
    );

    // The rows below scroll into view.
    final hide = find.byKey(const Key('app-downloads-hide'));
    await tester.ensureVisible(hide);
    await tester.pumpAndSettle();
    expect(hide.hitTestable(), findsOneWidget);

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byKey(_panel), findsNothing);
    expect(find.byKey(_pill), findsOneWidget);
  });

  testWidgets('the brand action colour is blue, never green', (tester) async {
    await pumpFab(tester);
    final pill = tester.widget<Material>(find.byKey(_pill));
    expect(pill.color, PaymentTokens.blue);
  });

  testWidgets('each download opens the right link', (tester) async {
    await pumpFab(tester, platform: TargetPlatform.macOS);
    await openPanel(tester);
    expect(find.text('macOS'), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-downloads-computer')));
    await tester.tap(find.byKey(const Key('app-downloads-android')));
    await tester.tap(find.byKey(const Key('app-downloads-iphone')));
    await tester.pumpAndSettle();

    expect(opened, [
      Uri.parse(AtlasDownloads.macOS),
      Uri.parse(AppStoreLinks.googlePlay),
      Uri.parse(AppStoreLinks.appStore),
    ]);
  });

  testWidgets('"See all downloads" goes to /apps', (tester) async {
    await pumpFab(tester);
    await openPanel(tester);

    await tester.tap(find.byKey(const Key('app-downloads-all')));
    await tester.pumpAndSettle();

    expect(find.text('apps page'), findsOneWidget);
    expect(opened, isEmpty);
  });

  testWidgets('on a phone or tablet the computer row goes to /apps', (
    tester,
  ) async {
    // No platform given: the test host reports Android, which Atlas skips.
    await pumpFab(tester, platform: null);
    await openPanel(tester);
    expect(find.text('Windows · macOS · Linux'), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-downloads-computer')));
    await tester.pumpAndSettle();

    expect(find.text('apps page'), findsOneWidget);
    expect(opened, isEmpty);
  });

  testWidgets('without onOpen the link opens in the browser', (tester) async {
    final launched = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    messenger.setMockMethodCallHandler(channel, (call) async {
      launched.add('${(call.arguments as Map)['url']}');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await pumpFab(tester, withOnOpen: false);
    await openPanel(tester);
    await tester.tap(find.byKey(const Key('app-downloads-android')));
    await tester.pumpAndSettle();

    expect(launched, [AppStoreLinks.googlePlay]);
  });

  testWidgets('"Hide for now" hides it and remembers until when', (
    tester,
  ) async {
    await pumpFab(tester);
    await openPanel(tester);

    final before = DateTime.now();
    await tester.tap(find.byKey(const Key('app-downloads-hide')));
    await tester.pumpAndSettle();

    expect(find.byKey(_panel), findsNothing);
    expect(find.byKey(_pill), findsNothing);
    expect(find.text('page'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    final until = DateTime.fromMillisecondsSinceEpoch(
      prefs.getInt(kAppDownloadsHiddenUntilKey)!,
    );
    // hideFor is three days in pumpFab.
    expect(
      until.isAfter(before.add(const Duration(days: 3, seconds: -1))),
      isTrue,
    );
    expect(
      until.isBefore(DateTime.now().add(const Duration(days: 3, seconds: 1))),
      isTrue,
    );
  });

  testWidgets('"Hide for now" still hides when the store cannot write', (
    tester,
  ) async {
    SharedPreferencesStorePlatform.instance = _ReadOnlyStore();

    await pumpFab(tester);
    await openPanel(tester);
    await tester.tap(find.byKey(const Key('app-downloads-hide')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(_pill), findsNothing);
    expect(find.byKey(_panel), findsNothing);
  });

  testWidgets('stays hidden while the hide-until date is ahead', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      kAppDownloadsHiddenUntilKey: DateTime.now()
          .add(const Duration(days: 2))
          .millisecondsSinceEpoch,
    });

    await pumpFab(tester);

    expect(find.text('page'), findsOneWidget);
    expect(find.byKey(_pill), findsNothing);
  });

  testWidgets('comes back once the hide-until date has passed', (tester) async {
    SharedPreferences.setMockInitialValues({
      kAppDownloadsHiddenUntilKey: DateTime.now()
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch,
    });

    await pumpFab(tester);

    expect(find.byKey(_pill), findsOneWidget);
  });

  testWidgets('a stored value it cannot read shows the button', (tester) async {
    SharedPreferences.setMockInitialValues({
      kAppDownloadsHiddenUntilKey: 'not a date',
    });

    await pumpFab(tester);

    expect(tester.takeException(), isNull);
    expect(find.byKey(_pill), findsOneWidget);
  });

  testWidgets('off anywhere but the web', (tester) async {
    await pumpFab(tester, enabled: false);

    expect(find.text('page'), findsOneWidget);
    expect(find.byKey(_pill), findsNothing);
  });

  testWidgets('never inside the native app (AppLauncherHost)', (tester) async {
    await pumpFab(
      tester,
      wrap: (fab) => AppLauncherHost(onOpenLauncher: () {}, child: fab),
    );

    expect(find.text('page'), findsOneWidget);
    expect(find.byKey(_pill), findsNothing);
  });

  testWidgets('sits above the bottom bar on narrow screens', (tester) async {
    await pumpFab(tester, size: const Size(400, 800));
    expect(bottomOf(tester), 88);
  });

  testWidgets('sits in the corner on wide screens', (tester) async {
    await pumpFab(tester, size: const Size(1440, 900));
    expect(bottomOf(tester), 16);
  });
}
