import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, FlipperMessenger;
import 'dart:async';

import 'package:flipper_dashboard/features/bar_mode/bar_mode_settings.dart';
import 'package:flipper_dashboard/features/branch_location/branch_location_backfill.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/hotel_mode/hotel_mode_settings.dart';
import 'package:flipper_dashboard/features/personal_finance/personal_shell.dart';
import 'package:flipper_dashboard/features/service_mode_switch.dart';
import 'package:flipper_dashboard/dashboard_quick_apps_navigation.dart';
import 'package:flipper_dashboard/hooks/use_tenant_names_realtime.dart';
import 'package:flipper_dashboard/layout.dart';
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/pos_system_status_strip.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/account_mode/account_mode_providers.dart';
import 'package:flipper_models/services/branch_document_settings_service.dart';
import 'package:flipper_models/services/tenant_name_sync.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/app_shortcuts_platform.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/notifications/engagement_push.dart'
    show
        kNewSaleEngagementAction,
        registerEngagementActionHandler,
        unregisterEngagementActionHandler;
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_web/core/utils/ditto_singleton.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:permission_handler/permission_handler.dart' as permission;
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:stacked/stacked.dart';
import 'package:stacked_services/stacked_services.dart';

/// Whether a mode change seen by the home was made on another device and is
/// worth saying so: a real change between two server-backed readings, not
/// made here. The first server-backed reading only sets the baseline, however
/// late it arrives, and a cached fallback (`fromServer: false`) never counts.
@visibleForTesting
bool shouldAnnounceModeSwitch({
  required AccountModeReading? before,
  required AccountModeReading now,
  required bool switchedHere,
}) =>
    before != null &&
    before.fromServer &&
    now.fromServer &&
    before.mode != now.mode &&
    !switchedHere;

/// The authenticated home. A personal-mode account (`docs/personal_mode.md`)
/// gets [PersonalShell]; every other account gets the business app exactly as
/// before. The mode is live, so a switch made on another device swaps shells
/// here without a navigation.
class FlipperApp extends HookConsumerWidget {
  const FlipperApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.read(accountModeStoreProvider);
    final businessId = store.activeBusinessId() ?? '';
    // A switch made on another device swaps the shell here too; say why, so
    // it never looks like the app changed on its own.
    ref.listen(accountModeProvider(businessId), (previous, next) {
      final now = next.value;
      if (now == null ||
          !shouldAnnounceModeSwitch(
            before: previous?.value,
            now: now,
            switchedHere: store.switchedHereRecently(businessId, now.mode),
          )) {
        return;
      }
      final l10n = context.flipperL10n;
      ScaffoldMessenger.maybeOf(context)?.showFlipperMessage(
        now.mode.isPersonal
            ? l10n.personalMoneySwitchedElsewherePersonal
            : l10n.personalMoneySwitchedElsewhereBusiness,
        key: const ValueKey('account-mode-switched-elsewhere'),
        // Long: they did not ask for this, so they may not be looking.
        duration: const Duration(seconds: 20),
        tone: FlipperMessageTone.warning,
      );
    });
    if (watchAccountMode(ref).isPersonal) return const PersonalShell();
    return const _BusinessFlipperApp();
  }
}

class _BusinessFlipperApp extends HookConsumerWidget {
  const _BusinessFlipperApp();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coreViewModel = useMemoized(() => CoreViewModel());

    // Handles initialization and lifecycle events.
    useEffect(() {
      _initServices(context, coreViewModel);
      unawaited(
        _promptBranchLocation(context, ref.read(branchServicesProvider)),
      );
      final observer = _AppLifecycleObserver(() => _handleResumedState(ref));
      WidgetsBinding.instance.addObserver(observer);
      // A "record a sale" push opens the POS, but only once this business
      // home is up: a tap read during startup waits for it here.
      registerEngagementActionHandler(
        kNewSaleEngagementAction,
        _openPosForPush,
      );
      return () {
        WidgetsBinding.instance.removeObserver(observer);
        unregisterEngagementActionHandler(
          kNewSaleEngagementAction,
          _openPosForPush,
        );
      };
    }, [coreViewModel]);

    return ViewModelBuilder<CoreViewModel>.nonReactive(
      key: const Key('mainApp'),
      viewModelBuilder: () => coreViewModel,
      builder: (context, model, child) => FlipperScaffold(model: model),
    );
  }

  static void _openPosForPush() => unawaited(
    locator<RouterService>().navigateTo(CheckOutRoute(isBigScreen: false)),
  );

  void _initServices(BuildContext context, CoreViewModel model) {
    _disableScreenshots();
    _requestPermissions();
    ProxyService.status.updateStatusColor();
    unawaited(getIt<SettingsService>().hydrateToggleStatesFromSettings());
    unawaited(_redirectToServiceModeWhenBranchEnabled());
    unawaited(_hydrateBranchDocumentSettings());
    // ProxyService.dynamicLink.handleDynamicLink(context);
    if (isAndroid || isIos) {
      _startNFCForModel(model);
    }
  }

  void _handleResumedState(WidgetRef ref) {
    ProxyService.status.updateStatusColor();
    // Pick up business/branch renames made in Supabase while backgrounded.
    // Throttled inside catchUp; offline is a logged no-op.
    unawaited(
      TenantNameSync.catchUp().then((changed) {
        if (!changed) return;
        try {
          invalidateTenantNameProviders(ref);
        } catch (_) {
          // Widget disposed while the catch-up ran; nothing left to refresh.
        }
      }),
    );
  }

  /// Safety net when a login path lands on [FlipperApp] before branch settings
  /// hydrate.
  ///
  /// Which surface this terminal opens is [startupServiceMode]: the device's
  /// own pick when it has one, else the branch default — and never a service
  /// mode on a phone. A property running both a
  /// front desk and a bar counter is exactly why the pick is per device.
  /// Pull the branch's document branding (the company stamp) into the local
  /// cache and keep watching it.
  ///
  /// Deliberately independent of the service-mode redirect above: the stamp is
  /// only read when someone generates a PDF, so it must never sit in front of
  /// the decision about which screen to open. Not hotel-specific either — the
  /// leads proforma stamps itself on branches that never enable Hotel Mode.
  Future<void> _hydrateBranchDocumentSettings() async {
    try {
      await BranchDocumentSettingsService.hydrateForActiveBranch();
      BranchDocumentSettingsService.startWatchingActiveBranch();
    } catch (_) {
      // A branch with no branding document is the normal case.
    }
  }

  /// Android only: ask an owner/admin standing at a branch that still has
  /// placeholder coordinates to save the real ones. Waits so it never lands
  /// on top of the startup permission requests or the service-mode redirect.
  Future<void> _promptBranchLocation(
    BuildContext context,
    BranchServices services,
  ) async {
    if (!services.isAndroid) return;
    await waitForViewSize();
    await Future<void>.delayed(const Duration(seconds: 8));
    if (!context.mounted) return;
    await maybePromptBranchLocationBackfill(context, services);
  }

  Future<void> _redirectToServiceModeWhenBranchEnabled() async {
    final router = locator<RouterService>();
    final routeAtStart = router.router.current.name;
    if (routeAtStart == BarModeHostRoute.name ||
        routeAtStart == HotelModeHostRoute.name) {
      return;
    }

    // Phone or desktop is decided from the view width, which is zero until
    // the first metrics arrive and while a desktop window starts minimized.
    await waitForViewSize();

    // Act on what the local cache already knows before waiting on the network.
    // `hydrateForActiveBranch` blocks for up to 12 seconds when a branch has no
    // remote document, and doing that for hotel first left a bar-only branch
    // sitting on POS for the whole timeout.
    if (_navigateToCachedServiceMode(router, routeAtStart)) {
      HotelModeSettings.startWatchingActiveBranch();
      BarModeSettings.startWatchingActiveBranch();
      return;
    }

    // Nothing cached: hydrate both together rather than end to end, so the
    // cold path costs one timeout instead of two.
    await hydrateOfferedServiceModes(
      () => Future.wait([
        HotelModeSettings.hydrateForActiveBranch(),
        BarModeSettings.hydrateForActiveBranch(),
      ]),
      phone: isPhoneLayout,
    );
    HotelModeSettings.startWatchingActiveBranch();
    BarModeSettings.startWatchingActiveBranch();

    _navigateToCachedServiceMode(router, routeAtStart);
  }

  /// Navigates to whichever service mode the local cache reports for this
  /// device. Returns whether it navigated.
  bool _navigateToCachedServiceMode(
    RouterService router,
    String? routeAtStart,
  ) {
    if (router.router.current.name != routeAtStart) return false;

    switch (startupServiceMode) {
      case ServiceMode.hotel:
        router.navigateTo(HotelModeHostRoute());
        return true;
      case ServiceMode.bar:
        router.navigateTo(BarModeHostRoute());
        return true;
      case ServiceMode.pos:
        return false;
    }
  }

  Future<void> _startNFCForModel(CoreViewModel model) async {
    // TODO: NFC logic is commented out, preserving original state.
  }

  void _disableScreenshots() {
    if (!kDebugMode &&
        !isDesktopOrWeb &&
        ProxyService.remoteConfig.enableTakingScreenShoot()) {
      // FlutterWindowManager.addFlags(FlutterWindowManager.FLAG_SECURE);
    }
  }

  void _requestPermissions() {
    // The browser has no storage permission to grant; web runs the POS too.
    if (!kIsWeb && !isWindows && !isMacOs && !isIos) {
      [
        permission.Permission.storage,
        permission.Permission.notification,
      ].request();
    }
  }
}

class FlipperScaffold extends HookConsumerWidget {
  const FlipperScaffold({Key? key, required this.model}) : super(key: key);
  final CoreViewModel model;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = useState<List<LogicalKeyboardKey>>([]);
    final focusNode = useFocusNode();
    final statusText = ref.watch(statusTextProvider).value ?? "";
    // Desktop widths render the status inside the shell as a compact strip
    // ([PosSystemStatusStrip] in [DashboardLayout]); the full-width bar stays
    // for the mobile layout only.
    final useDesktopShell =
        MediaQuery.sizeOf(context).width >=
        PosLayoutBreakpoints.mobileLayoutMaxWidth;

    return KeyboardListener(
      focusNode: focusNode,
      autofocus: true,
      onKeyEvent: (event) => _handleKeyEvent(event, keys, model),
      child: Scaffold(
        extendBody: true,
        appBar: statusText.isNotEmpty && !useDesktopShell
            ? const StatusAppBar()
            : null,
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            FocusScope.of(context).unfocus();
            if (getIt.isRegistered<StartupViewModel>()) {
              getIt<StartupViewModel>().updateUserActivity();
            } else if (kDebugMode) {
              debugPrint('StartupViewModel is not registered');
            }
          },
          child: const FlipperAppBody(),
        ),
      ),
    );
  }

  void _handleKeyEvent(
    KeyEvent event,
    ValueNotifier<List<LogicalKeyboardKey>> keys,
    CoreViewModel model,
  ) {
    final key = event.logicalKey;
    if (event is KeyDownEvent) {
      if (keys.value.contains(key)) return;
      keys.value = [...keys.value, key];
      model.handleKeyBoardEvents(event: event);
    } else {
      keys.value = keys.value.where((k) => k != key).toList();
    }
  }
}

class StatusAppBar extends ConsumerWidget implements PreferredSizeWidget {
  const StatusAppBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final statusText = ref.watch(statusTextProvider).value ?? "";
    final statusColor = ref.watch(statusColorProvider).value ?? Colors.black;
    final delegation = PosSystemStatusStrip.delegationMessage(
      ref,
      context.flipperL10n,
      statusText,
    );

    return AppBar(
      title: Center(
        child: Text(delegation ?? statusText, style: _appBarTextStyle()),
      ),
      backgroundColor: delegation == null ? statusColor : PosTokens.blue,
      automaticallyImplyLeading: false,
    );
  }

  TextStyle _appBarTextStyle() => const TextStyle(
    fontSize: 16.0,
    fontWeight: FontWeight.w300,
    color: Colors.white,
  );

  @override
  Size get preferredSize => const Size.fromHeight(25); // Simplified height logic
}

class FlipperAppBody extends StatelessWidget {
  const FlipperAppBody({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _DashboardShortcutLaunchHost(
      child: StreamBuilder<Tenant?>(
        stream: ProxyService.strategy.authState(
          branchId: ProxyService.box.getBranchId() ?? '',
        ),
        builder: (context, snapshot) => const DashboardLayout(),
      ),
    );
  }
}

/// Applies native cold-start shortcut intent plus persisted warm shortcut ([kPendingLauncherShortcutPageKey]).
class _DashboardShortcutLaunchHost extends StatefulWidget {
  const _DashboardShortcutLaunchHost({required this.child});

  final Widget child;

  @override
  State<_DashboardShortcutLaunchHost> createState() =>
      _DashboardShortcutLaunchHostState();
}

class _DashboardShortcutLaunchHostState
    extends State<_DashboardShortcutLaunchHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_applyPendingLauncherShortcuts());
    });
  }

  Future<void> _applyPendingLauncherShortcuts() async {
    final cold = await AppShortcutsPlatform.consumePendingShortcutPage();
    final boxed = ProxyService.box.readString(
      key: kPendingLauncherShortcutPageKey,
    );
    final target = (cold != null && cold.isNotEmpty) ? cold : boxed;
    if (!mounted || target == null || target.isEmpty) return;

    final ctx = context;
    if (!ctx.mounted) return;

    final width = MediaQuery.sizeOf(ctx).width;
    final isBigScreen = width >= PosLayoutBreakpoints.mobileLayoutMaxWidth;
    try {
      await navigateToDashboardAppPage(
        context: ctx,
        isBigScreen: isBigScreen,
        page: target,
      );
      if (!mounted) return;
      ProxyService.box.remove(key: kPendingLauncherShortcutPageKey);
    } catch (_) {
      // Leave boxed key when navigation fails (e.g. transient auth).
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A custom WidgetsBindingObserver to handle app lifecycle events functionally.
class _AppLifecycleObserver extends WidgetsBindingObserver {
  final VoidCallback onResumed;

  _AppLifecycleObserver(this.onResumed);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      onResumed();
    } else if (state == AppLifecycleState.detached) {
      // Clean up while Dart FFI is still alive — native Ditto threads must not
      // outlive closed callbacks after isolate teardown / hot restart.
      EventBus().dispose();
      unawaited(_cleanupDitto());
    }
  }

  /// Clean up Ditto singleton to ensure proper resource disposal
  Future<void> _cleanupDitto() async {
    try {
      await DittoSingleton.instance.dispose();
      debugPrint('✅ Ditto singleton disposed on app shutdown');
    } catch (e) {
      debugPrint('⚠️ Error disposing Ditto singleton on app shutdown: $e');
    }
  }
}
