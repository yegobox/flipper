import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_dashboard/AdminControl.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_settings_nav.dart';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_catalog.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_telemetry.dart';
import 'package:flipper_dashboard/features/till_hardware_section.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart' show Setting;
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

/// Reads nothing from the sync layer; every toggle starts off.
class _QuietSettings extends SettingsService {
  @override
  Future<Setting?> settings() async => null;
  @override
  void getAdminPinToggleState() {}
  @override
  void getPriceQuantityAdjustmentToggleState() {}
  @override
  void getCurrencyDecimalToggleState() {}

  bool _pinOn = false;
  @override
  bool get isAdminPinEnabled => _pinOn;

  /// What the settings load does when it finds the PIN on.
  void loadPinOn() {
    _pinOn = true;
    notifyListeners();
  }
}

class _MockRouter extends Mock implements RouterService {}

/// Records analytics events instead of sending them.
class _Recorder implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];

  @override
  Future<void> track(
    String event, {
    Map<String, Object?> properties = const {},
  }) async => events.add((event, Map.of(properties)));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The desktop Management Dashboard: a category sidebar, one category at a
/// time, and search across every setting.
void main() {
  setUpAll(() => registerFallbackValue(AdminControlRoute()));

  setUp(() {
    final box = MockBox();
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(null);
    when(() => box.getBranchId()).thenReturn('branch-1');
    when(() => box.getUserId()).thenReturn(null);
    when(() => box.receiptLogoBase64()).thenReturn(null);
    when(() => box.forceUPSERT()).thenReturn(false);
    when(() => box.stopTaxService()).thenReturn(false);
    when(() => box.switchToCloudSync()).thenReturn(false);
    when(() => box.getUserLoggingEnabled()).thenReturn(false);
    when(() => box.setUserLoggingEnabled(any())).thenAnswer((_) async {});
    when(() => box.doneDownloadingAsset()).thenReturn(true);
    if (getIt.isRegistered<LocalStorage>()) getIt.unregister<LocalStorage>();
    getIt.registerSingleton<LocalStorage>(box);
    if (locator.isRegistered<SettingsService>()) {
      locator.unregister<SettingsService>();
    }
    locator.registerSingleton<SettingsService>(_QuietSettings());
    if (!locator.isRegistered<RouterService>()) {
      locator.registerSingleton<RouterService>(_MockRouter());
    }
  });

  Future<void> pump(WidgetTester tester, {double width = 1400}) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          onlineShopAvailableProvider.overrideWith((ref) => true),
          whatsAppSetupAvailableProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates:
              FlipperAppLocalizations.localizationsDelegates,
          supportedLocales: FlipperAppLocalizations.supportedLocales,
          home: const AdminControl(),
        ),
      ),
    );
    await tester.pump();
  }

  Finder category(SettingsCategory c) =>
      find.byKey(ValueKey('admin-category-${c.name}'));

  testWidgets('opens on Account, one category at a time', (tester) async {
    await pump(tester);
    final l10n = FlipperL10n.current;
    expect(find.byType(SettingsSidebar), findsOneWidget);
    for (final c in [
      SettingsCategory.account,
      SettingsCategory.sales,
      SettingsCategory.security,
      SettingsCategory.danger,
    ]) {
      expect(category(c), findsOneWidget, reason: c.name);
    }
    expect(find.text(l10n.userManagement), findsOneWidget);
    expect(find.text(l10n.decimals), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every desktop entry has a widget', (tester) async {
    // The screen is built from a switch on the entry id; a catalog entry
    // with no case would show in search and render nothing.
    await pump(tester);
    final state = tester.state<State<AdminControl>>(find.byType(AdminControl));
    final missing = [
      for (final e in settingsCatalog)
        if (e.platforms.contains(SettingsPlatform.desktop) &&
            !adminControlBuilds(state, e))
          e.id,
    ];
    expect(missing, isEmpty);
  });

  testWidgets('a hidden setting is neither counted nor found', (tester) async {
    // Admin PIN off: Reset admin PIN has nothing to show.
    await pump(tester);
    final visible = settingsCatalog.where(
      (e) =>
          e.platforms.contains(SettingsPlatform.desktop) &&
          !e.isDeprecated &&
          (e.id != 'security.reset_admin_pin' &&
              e.id != 'service.this_device' &&
              e.id != 'devices.till_hardware' &&
              e.id != 'notifications.whatsapp_setup'),
    );
    expect(
      find.text(FlipperL10n.current.adminSearchSettings(visible.length)),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('admin-settings-search')),
      'reset pin',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('admin-result-security.reset_admin_pin')),
      findsNothing,
    );
  });

  testWidgets('panels stay mounted; till hardware scans once per screen', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    var scans = 0;
    debugPrinterLister = () async {
      scans++;
      return const [];
    };
    try {
      await pump(tester);
      await tester.tap(category(SettingsCategory.devices));
      await tester.pump();
      expect(scans, 1);
      final section = tester.state(find.byType(TillHardwareSection));
      final delegation = tester.state(
        find.byType(TransactionDelegationSettings),
      );

      await tester.tap(category(SettingsCategory.sales));
      await tester.pump();
      expect(find.byType(TillHardwareSection), findsNothing);
      // Parked offstage, not disposed: a pending save still lands.
      expect(delegation.mounted, isTrue);
      await tester.enterText(
        find.byKey(const ValueKey('admin-settings-search')),
        'printer',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('admin-result-devices.till_hardware')),
      );
      await tester.pump();
      await tester.tap(category(SettingsCategory.devices));
      await tester.pump();

      expect(scans, 1);
      expect(tester.state(find.byType(TillHardwareSection)), same(section));
      expect(
        tester.state(find.byType(TransactionDelegationSettings)),
        same(delegation),
      );
      expect(tester.takeException(), isNull);
      // Print delegation (also under Devices) starts a short timer.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugResetPrinterDirectory();
    }
  });

  testWidgets('usage: a switch, each panel once, and a search', (tester) async {
    final analytics = _Recorder();
    SettingsTelemetry.debugAnalytics = analytics;
    addTearDown(() => SettingsTelemetry.debugAnalytics = null);
    List<String> used(String action) => [
      for (final (event, props) in analytics.events)
        if (event == AnalyticsEvents.featureUsed &&
            props[AnalyticsProperties.action] == action)
          props['setting_id']! as String,
    ];

    await pump(tester);
    await tester.pump();
    // Account opens first: its panels count as opened, once.
    expect(used('opened'), containsAll(['account.profile']));
    final firstOpens = used('opened').length;
    await tester.tap(category(SettingsCategory.sales));
    await tester.pump();
    await tester.tap(category(SettingsCategory.account));
    await tester.pump();
    await tester.pump();
    expect(used('opened'), hasLength(firstOpens));

    final logging = settingsEntryById('data.user_logging')!;
    await tester.tap(category(SettingsCategory.data));
    await tester.pump();
    await tester.tap(find.text(logging.title(FlipperL10n.current)));
    await tester.pump();
    expect(used('changed'), ['data.user_logging']);
    expect(analytics.events.last.$2['value'], isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('admin-settings-search')),
      'jane@example.com',
    );
    await tester.pump(const Duration(seconds: 2));
    final search = analytics.events.lastWhere(
      (e) => e.$1 == AnalyticsEvents.settingsSearch,
    );
    expect(search.$2, {
      'surface': 'desktop',
      'query_length': 16,
      'result_count': 0,
    });
  });

  testWidgets('a category shows its switches, grouped', (tester) async {
    await pump(tester);
    final l10n = FlipperL10n.current;
    await tester.tap(category(SettingsCategory.sales));
    await tester.pump();
    expect(find.text(l10n.posDefault), findsOneWidget);
    expect(
      find.text(l10n.adminGroupSalesPricing.toUpperCase()),
      findsOneWidget,
    );
    expect(find.text(l10n.decimals), findsOneWidget);
    expect(find.text(l10n.userManagement), findsNothing);
  });

  testWidgets('search lists matches from every category', (tester) async {
    await pump(tester);
    await tester.enterText(
      find.byKey(const ValueKey('admin-settings-search')),
      'pin',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('admin-result-security.admin_pin')),
      findsOneWidget,
    );
    // Users mention PIN in their keywords.
    expect(
      find.byKey(const ValueKey('admin-result-account.users')),
      findsOneWidget,
    );
  });

  testWidgets('picking a result opens its category and flashes it', (
    tester,
  ) async {
    await pump(tester);
    await tester.enterText(
      find.byKey(const ValueKey('admin-settings-search')),
      'decimals',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-result-sales.decimals')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(FlipperL10n.current.decimals), findsOneWidget);
    expect(find.byType(SettingsSearchResultRow), findsNothing);
    // The flash ends on its own.
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('no match says so', (tester) async {
    await pump(tester);
    await tester.enterText(
      find.byKey(const ValueKey('admin-settings-search')),
      'zzzz',
    );
    await tester.pump();
    final l10n = FlipperL10n.current;
    expect(find.text(l10n.adminNoSettingMatches('zzzz')), findsOneWidget);
    expect(find.text(l10n.settingsSearchNoMatch), findsOneWidget);
  });

  testWidgets('Ctrl+K focuses search', (tester) async {
    await pump(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('admin-settings-search')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.focusNode?.hasFocus, isTrue);
  });

  testWidgets('openAdminControl(entryId:) opens on that setting', (
    tester,
  ) async {
    final router = _MockRouter();
    when(() => router.navigateTo(any())).thenAnswer((_) async => null);
    await openAdminControl(router: router, entryId: 'security.admin_pin');
    await pump(tester);
    await tester.pump();
    expect(find.text(FlipperL10n.current.administratorPin), findsOneWidget);
    expect(find.text(FlipperL10n.current.userManagement), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a deep link waits for its gate, then reveals the entry', (
    tester,
  ) async {
    final router = _MockRouter();
    when(() => router.navigateTo(any())).thenAnswer((_) async => null);
    await openAdminControl(router: router, entryId: 'security.reset_admin_pin');
    await pump(tester);
    await tester.pump();
    final l10n = FlipperL10n.current;
    expect(find.text(l10n.resetAdministratorPin), findsNothing);

    // The PIN flag loads after the screen opened, later than a flash lasts.
    await tester.pump(const Duration(seconds: 2));
    (locator<SettingsService>() as _QuietSettings).loadPinOn();
    await tester.pump();
    await tester.pump();
    final anchor = tester.widget<SettingsEntryAnchor>(
      find.byWidgetPredicate(
        (w) =>
            w is SettingsEntryAnchor &&
            w.entry.id == 'security.reset_admin_pin',
      ),
    );
    expect(anchor.highlighted, isTrue);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a newer choice cancels a deep link still waiting', (
    tester,
  ) async {
    final router = _MockRouter();
    when(() => router.navigateTo(any())).thenAnswer((_) async => null);
    await openAdminControl(router: router, entryId: 'security.reset_admin_pin');
    await pump(tester);
    await tester.pump();
    await tester.tap(category(SettingsCategory.sales));
    await tester.pump();

    (locator<SettingsService>() as _QuietSettings).loadPinOn();
    await tester.pump();
    await tester.pump();
    expect(find.text(FlipperL10n.current.posDefault), findsOneWidget);
    expect(find.text(FlipperL10n.current.resetAdministratorPin), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('parked panels never take keyboard focus', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    debugPrinterLister = () async => const [];
    // Nodes Tab can reach that sit inside the print delegation panel.
    int reachableInDelegation() => FocusManager
        .instance
        .rootScope
        .traversalDescendants
        .where(
          (node) =>
              node.context
                  ?.findAncestorWidgetOfExactType<
                    TransactionDelegationSettings
                  >() !=
              null,
        )
        .length;
    try {
      await pump(tester);
      await tester.tap(category(SettingsCategory.devices));
      await tester.pump();
      expect(reachableInDelegation(), greaterThan(0));

      await tester.tap(category(SettingsCategory.sales));
      await tester.pump();
      expect(
        find.byType(TransactionDelegationSettings, skipOffstage: false),
        findsOneWidget,
      );
      expect(reachableInDelegation(), 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugResetPrinterDirectory();
    }
  });

  testWidgets('a narrow window swaps the sidebar for chips', (tester) async {
    await pump(tester, width: 800);
    expect(find.byType(SettingsSidebar), findsNothing);
    expect(find.byType(SettingsCategoryChips), findsOneWidget);
    await tester.tap(category(SettingsCategory.sales));
    await tester.pump();
    expect(find.text(FlipperL10n.current.posDefault), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('a deprecated setting', () {
    setUp(() {
      debugSettingsCatalogOverride = [
        for (final e in settingsCatalog)
          e.id == 'sales.decimals' || e.id == 'account.users'
              ? e.deprecated(
                  SettingsDeprecation(
                    since: DateTime(2026, 12, 1),
                    removeAfter: DateTime(2027, 2, 1),
                    reason: 'test',
                  ),
                )
              : e,
      ];
    });
    tearDown(() => debugSettingsCatalogOverride = null);

    testWidgets('shows on desktop with a Being removed tag', (tester) async {
      await pump(tester);
      final tag = find.text(FlipperL10n.current.settingsBeingRemoved);
      // account.users, a card on the Account page.
      expect(tag, findsOneWidget);
      await tester.tap(category(SettingsCategory.sales));
      await tester.pump();
      // sales.decimals, a row in a group card.
      expect(tag, findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('admin-settings-search')),
        'decimals',
      );
      await tester.pump();
      // And in search results.
      expect(tag, findsOneWidget);
    });
  });
}
