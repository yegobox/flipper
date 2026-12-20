import 'dart:async';

import 'package:flipper_dashboard/features/admin/sections/admin_actions.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_profile_card.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_settings_nav.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_style.dart';
import 'package:flipper_dashboard/features/admin/sections/receipt_logo_card.dart';
import 'package:flipper_dashboard/features/admin/sections/sms_notifications_card.dart';
import 'package:flipper_dashboard/features/admin/widgets/cash_reset_dialog.dart';
import 'package:flipper_dashboard/features/config/widgets/system_config_modal.dart';
import 'package:flipper_dashboard/features/daily_report_recipients/daily_report_recipients_settings.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_catalog.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_search.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_telemetry.dart';
import 'package:flipper_dashboard/features/admin/widgets/language_settings_card.dart';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_dashboard/features/admin/widgets/sms_bridge_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_mode_admin_section.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_mode_admin_section.dart';
import 'package:flipper_dashboard/features/personal_finance/personal_mode_switch.dart';
import 'package:flipper_dashboard/features/service_mode_device_section.dart';
import 'package:flipper_dashboard/features/service_mode_shell.dart';
import 'package:flipper_dashboard/features/service_mode_switch.dart';
import 'package:flipper_dashboard/features/till_hardware_section.dart';
import 'package:flipper_dashboard/ReinitializeEbm.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/TaxSettingsModal.dart';
import 'package:flipper_dashboard/TenantManagement.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_models/account_mode/account_mode.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:stacked_services/stacked_services.dart';
import 'modals/_isBranchEnableForPayment.dart';
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flipper_dashboard/widgets/admin_dashboard_svgs.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';

bool _adminControlOpen = false;

/// The setting [openAdminControl] was asked to show, read once by the screen.
String? _pendingEntryId;

/// Opens [AdminControl] unless it is already open.
///
/// Every entry point (POS rail gear, bar floor, hotel rooms) goes through here.
/// A plain `navigateTo` per tap stacked one Admin screen per click, and each
/// one re-ran the printer scan in [TillHardwareSection], which froze the till.
/// `navigateTo` completes when the route pops, so the latch clears on close.
/// Callers fire this from tap handlers without awaiting it, so a navigation
/// failure is logged here rather than surfacing as an unhandled async error.
///
/// [entryId] (a [settingsCatalog] id such as `notifications.whatsapp_setup`)
/// opens the screen on that setting, scrolled to and flashed.
Future<void> openAdminControl({RouterService? router, String? entryId}) async {
  if (_adminControlOpen) return;
  _adminControlOpen = true;
  _pendingEntryId = entryId;
  try {
    await (router ?? locator<RouterService>()).navigateTo(AdminControlRoute());
  } catch (e, s) {
    talker.error('openAdminControl: navigation failed', e, s);
  } finally {
    _adminControlOpen = false;
  }
}

class AdminControl extends ConsumerStatefulWidget {
  const AdminControl({super.key});

  @override
  ConsumerState<AdminControl> createState() => _AdminControlState();
}

class _AdminControlState extends ConsumerState<AdminControl> {
  final navigator = locator<RouterService>();
  bool isPosDefault = false;
  bool isOrdersDefault = true;
  bool enableDebug = false;
  bool filesDownloaded = false;
  bool forceUPSERT = false;
  bool stopTaxService = false;
  bool switchToCloudSync = false;
  bool enableAutoAddSearch = false;
  bool userLoggingEnabled = false;
  final settingsService = locator<SettingsService>();

  /// [serviceModeRevision] when this screen opened. The Bar / Hotel toggles and
  /// the device picker only change the mode; leaving Settings is what moves the
  /// terminal onto that mode's own screen.
  late final int _serviceModeRevisionAtOpen;

  final _profileCardKey = GlobalKey<AdminProfileCardState>();

  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'admin-settings-search');
  final _paneScroll = ScrollController();
  final _searchReporter = SettingsSearchReporter(surface: 'desktop');

  /// Panels already reported as opened on this screen.
  final _panelsReported = <String>{};

  /// Panels are edited in place and have no tap of their own to count, so
  /// each reports `opened` once per screen, after the frame that first shows
  /// it under its category (picked, searched to or deep-linked).
  void _reportPanels(List<SettingsEntry> entries) {
    if (_query.isNotEmpty) return;
    final shown = [
      for (final e in entries)
        if (e.category == _category &&
            e.kind == SettingsKind.panel &&
            _panelsReported.add(e.id))
          e,
    ];
    if (shown.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final e in shown) {
        SettingsTelemetry.opened(e);
      }
    });
  }

  SettingsCategory _category = SettingsCategory.account;
  String _query = '';

  /// Panels (cards edited in place) stay mounted from the first time their
  /// category shows until the screen closes, as on the old single-scroll
  /// screen. Under another category or a search they are parked offstage
  /// under the same key, so their state survives: the SMS card's pending
  /// phone save, print delegation's writes, and [TillHardwareSection]'s
  /// printer scan, which froze tills when it re-ran.
  final _panelKeys = <String, GlobalKey>{};

  Widget _kept(SettingsEntry entry, Widget child) => KeyedSubtree(
    key: _panelKeys.putIfAbsent(
      entry.id,
      () => GlobalKey(debugLabel: entry.id),
    ),
    child: child,
  );

  /// A deep-linked entry still hidden by its gate (the admin PIN flag loads
  /// after start), revealed as soon as it becomes visible.
  SettingsEntry? _revealWhenVisible;

  /// The entry search or a deep link just jumped to; flashed briefly.
  String? _highlightId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    _serviceModeRevisionAtOpen = serviceModeRevision.value;
    final pending = _pendingEntryId == null
        ? null
        : settingsEntryById(_pendingEntryId!);
    _pendingEntryId = null;
    if (pending != null) {
      _category = pending.category;
      _revealWhenVisible = pending;
    }
    _readToggles();
  }

  /// Reads every toggle this screen shows; Refresh runs it again.
  void _readToggles() {
    final defaults = AdminActions.defaultApps();
    isPosDefault = defaults.pos;
    enableDebug = ProxyService.box.readBool(key: 'enableDebug') ?? false;
    isOrdersDefault = defaults.orders;
    filesDownloaded =
        ProxyService.box.readBool(key: 'doneDownloadingAsset') ?? true;
    forceUPSERT = ProxyService.box.forceUPSERT();
    stopTaxService = ProxyService.box.stopTaxService() ?? false;
    switchToCloudSync = ProxyService.box.switchToCloudSync() ?? false;
    enableAutoAddSearch = AdminActions.autoAddSearch();
    userLoggingEnabled = ProxyService.box.getUserLoggingEnabled() ?? false;
    settingsService.getAdminPinToggleState();
    settingsService.getPriceQuantityAdjustmentToggleState();
    settingsService.getCurrencyDecimalToggleState();
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _paneScroll.dispose();
    _searchReporter.dispose();
    if (serviceModeRevision.value != _serviceModeRevisionAtOpen) {
      // After the frame, once this route is off the stack, so the sync sees
      // the shell underneath rather than Settings.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => syncServiceModeShell(),
      );
    }
    super.dispose();
  }

  Future<void> toggleDownload(bool value) async {
    await ProxyService.box.writeBool(
      key: 'doneDownloadingAsset',
      value: !ProxyService.box.doneDownloadingAsset(),
    );
    ProxyService.strategy.reDownloadAsset();
    setState(() {
      filesDownloaded = ProxyService.box.doneDownloadingAsset();
    });
  }

  Future<void> toggleForceUPSERT(bool value) async {
    try {
      final isVatEnabled = ProxyService.box.vatEnabled();
      ProxyService.strategy.migrateToNewDateTime(
        branchId: ProxyService.box.getBranchId()!,
      );
      await ProxyService.strategy.variants(
        taxTyCds: isVatEnabled ? ['A', 'B', 'C'] : ['D'],
        branchId: ProxyService.box.getBranchId()!,
        fetchRemote: true,
      );
      await ProxyService.box.writeBool(
        key: 'forceUPSERT',
        value: !ProxyService.box.forceUPSERT(),
      );

      setState(() {
        forceUPSERT = ProxyService.box.forceUPSERT();
      });
    } catch (e) {
      rethrow;
    }
  }

  Future<void> toggleTaxService(bool value) async {
    await ProxyService.box.writeBool(
      key: 'stopTaxService',
      value: !ProxyService.box.stopTaxService()!,
    );
    //TODO: put this behind payment plan

    setState(() {
      stopTaxService = ProxyService.box.stopTaxService()!;
    });
  }

  void togglePos(bool value) {
    setState(() {
      isPosDefault = value;
      if (value) isOrdersDefault = false;
      AdminActions.setPosDefault(value);
    });
  }

  void toggleOrders(bool value) {
    setState(() {
      isOrdersDefault = value;
      if (value) isPosDefault = false;
      AdminActions.setOrdersDefault(value);
    });
  }

  void showReInitializeEbmDialog(BuildContext context) {
    showDialog(context: context, builder: (context) => ReInitializeEbmDialog());
  }

  Future<void> enableDebugFunc(bool value) async {
    // await DittoSyncCoordinator.instance.hydrate<Stock>();
    await ProxyService.box.writeBool(
      key: 'enableDebug',
      value: !ProxyService.box.enableDebug()!,
    );

    setState(() {
      enableDebug = ProxyService.box.enableDebug()!;
    });
  }

  Future<void> toggleAutoAddSearch(bool value) async {
    await AdminActions.setAutoAddSearch(value);
    setState(() {
      enableAutoAddSearch = value;
    });
  }

  Future<void> toggleUserLogging(bool value) async {
    await ProxyService.box.setUserLoggingEnabled(value);
    setState(() {
      userLoggingEnabled = value;
    });
  }

  // Return the write, so usage is reported once it has landed.
  Future<void> togglePriceQuantityAdjustment(bool value) =>
      AdminActions.setPriceQuantityAdjustment(value);

  Future<void> toggleCurrencyDecimal(bool value) =>
      AdminActions.setCurrencyDecimal(value);

  Future<void> toggleTicketReviewWorkflow(bool value) =>
      AdminActions.setTicketReviewWorkflow(value);

  @override
  Widget build(BuildContext context) {
    final titleFontSize = MediaQuery.sizeOf(context).width < 600 ? 16.0 : 20.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth > 900;

        return Scaffold(
          backgroundColor: kAdminScaffoldBg,
          appBar: AppBar(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: false,
            titleSpacing: 12,
            leadingWidth: 56,
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(
                height: 1,
                thickness: 1,
                color: Colors.grey.shade200,
              ),
            ),
            leading: IconButton(
              style: adminAppBarCircleIconStyle(),
              // Go back to wherever Admin was opened from (POS, bar floor…).
              // Pushing a fresh FlipperAppRoute here stacked a second
              // dashboard and dropped bar-floor users out of bar mode.
              // A mode switched here is applied straight away: turning Bar
              // and Hotel off must land on POS, not back on the bar floor
              // this screen was opened from.
              onPressed: () async {
                if (!navigator.router.canPop()) {
                  await navigator.clearStackAndShow(FlipperAppRoute());
                  return;
                }
                final modeChanged =
                    serviceModeRevision.value != _serviceModeRevisionAtOpen;
                // `pop`, not `back`: back returns before the route is gone,
                // and the sync must see the screen underneath.
                final popped = await navigator.pop();
                if (popped && modeChanged) syncServiceModeShell();
              },
              icon: const Icon(Icons.close, size: 22),
              tooltip: context.flipperL10n.close,
            ),
            title: Text(
              context.flipperL10n.managementDashboard,
              style: GoogleFonts.outfit(
                fontWeight: FontWeight.w700,
                fontSize: titleFontSize,
                color: Colors.black,
              ),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  splashRadius: 22,
                  onSelected: (value) {
                    if (value == 'refresh') {
                      // The profile card is only mounted under Account; it
                      // loads afresh whenever that category opens.
                      _profileCardKey.currentState?.reload();
                      setState(_readToggles);
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'refresh',
                      child: Row(
                        children: [
                          const Icon(Icons.refresh),
                          const SizedBox(width: 8),
                          Text(context.flipperL10n.refresh),
                        ],
                      ),
                    ),
                  ],
                  child: Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: kAdminAppBarIconCircleBorder),
                    ),
                    child: Icon(
                      Icons.more_vert,
                      size: 22,
                      color: Colors.grey.shade800,
                    ),
                  ),
                ),
              ),
            ],
          ),
          // Entry visibility reads the admin PIN and service mode.
          body: ListenableBuilder(
            listenable: Listenable.merge([
              settingsService,
              serviceModeRevision,
            ]),
            builder: (context, _) => _buildBody(context, isDesktop),
          ),
        );
      },
    );
  }

  // ── Layout ────────────────────────────────────────────────────────────

  /// Desktop entries that can show right now, in catalog order. Deprecated
  /// ones stay, tagged, until they are removed.
  List<SettingsEntry> _visibleEntries() => activeSettingsCatalog
      .where(
        (e) =>
            e.platforms.contains(SettingsPlatform.desktop) && e.isVisible(ref),
      )
      .toList();

  void _focusSearch() {
    _searchFocus.requestFocus();
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
  }

  /// Opens [entry]'s category, scrolls to it and flashes it.
  void _reveal(SettingsEntry entry) {
    _revealWhenVisible = null;
    _highlightTimer?.cancel();
    _searchController.clear();
    setState(() {
      _query = '';
      _category = entry.category;
      _highlightId = entry.id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = GlobalObjectKey(entry).currentContext;
      if (target != null && target.mounted) {
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 300),
          alignment: 0.1,
        );
      }
      _highlightTimer = Timer(const Duration(milliseconds: 1600), () {
        if (mounted) setState(() => _highlightId = null);
      });
    });
  }

  void _selectCategory(SettingsCategory category) {
    // A newer choice wins over a deep link still waiting for its gate.
    _revealWhenVisible = null;
    _searchController.clear();
    setState(() {
      _query = '';
      _category = category;
      _highlightId = null;
    });
    if (_paneScroll.hasClients) _paneScroll.jumpTo(0);
  }

  Widget _buildBody(BuildContext context, bool isDesktop) {
    final entries = _visibleEntries();
    final categories = [
      for (final c in SettingsCategory.values)
        if (entries.any((e) => e.category == c)) c,
    ];
    if (!categories.contains(_category) && categories.isNotEmpty) {
      _category = categories.first;
    }
    _reportPanels(entries);
    final search = _SettingsSearchField(
      key: const ValueKey('admin-settings-search'),
      controller: _searchController,
      focusNode: _searchFocus,
      hintText: context.flipperL10n.adminSearchSettings(entries.length),
      expand: true,
      onChanged: (value) {
        _revealWhenVisible = null;
        setState(() => _query = value.trim());
        _searchReporter.onQuery(
          value,
          searchSettings(
            entries,
            value,
            context.flipperL10n,
            fallback: lookupFlipperAppLocalizations(const Locale('en')),
          ).length,
        );
      },
    );
    final pane = ListenableBuilder(
      listenable: settingsService,
      builder: (context, _) => _query.isEmpty
          ? _buildCategoryPane(context, entries, isDesktop)
          : _buildResultsPane(context, entries, isDesktop),
    );

    final body = isDesktop
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSidebar(
                search: search,
                categories: categories,
                selected: _query.isEmpty ? _category : null,
                onSelect: _selectCategory,
              ),
              Expanded(child: pane),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: search,
              ),
              SettingsCategoryChips(
                categories: categories,
                selected: _query.isEmpty ? _category : null,
                onSelect: _selectCategory,
              ),
              Expanded(child: pane),
            ],
          );

    final waiting = _revealWhenVisible;
    if (waiting != null && entries.any((e) => e.id == waiting.id)) {
      _revealWhenVisible = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(waiting);
      });
    }
    final shown = _query.isEmpty
        ? {
            for (final e in entries)
              if (e.category == _category) e.id,
          }
        : const <String>{};
    final parked = [
      for (final e in entries)
        if (_panelKeys.containsKey(e.id) && !shown.contains(e.id)) e,
    ];

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _focusSearch,
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(child: body),
            // Positioned, so the 0x0 offstage box never sizes the Stack.
            if (parked.isNotEmpty)
              Positioned(
                left: 0,
                top: 0,
                right: 0,
                child: Offstage(
                  // Parked panels keep their state but never take Tab focus.
                  child: ExcludeFocus(
                    child: Column(
                      children: [
                        for (final e in parked)
                          _kept(e, _checked(e, _entryWidget(context, e))!),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryPane(
    BuildContext context,
    List<SettingsEntry> entries,
    bool isDesktop,
  ) {
    final l10n = context.flipperL10n;
    final inCategory = entries.where((e) => e.category == _category).toList();
    final children = <Widget>[];
    final grouped = <String>{};
    for (final entry in inCategory) {
      if (entry.kind == SettingsKind.toggle && entry.group != null) {
        final label = entry.group!(l10n);
        if (!grouped.add(label)) continue;
        final items = [
          for (final e in inCategory)
            if (e.kind == SettingsKind.toggle && e.group?.call(l10n) == label)
              ?_checked(e, _toggleItem(context, e)),
        ];
        if (items.isEmpty) continue;
        children.add(
          _SettingsGroupCard(
            group: _SettingsGroup(
              title: label,
              color: kAdminBarBlue,
              items: items,
            ),
            highlightId: _highlightId,
          ),
        );
        continue;
      }
      final built = _checked(entry, _entryWidget(context, entry));
      if (built == null) continue;
      final widget = entry.kind == SettingsKind.panel
          ? _kept(entry, built)
          : built;
      children.add(
        SettingsEntryAnchor(
          entry: entry,
          highlighted: _highlightId == entry.id,
          child: entry.isDeprecated
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SettingsDeprecatedTag(),
                    const SizedBox(height: 6),
                    widget,
                  ],
                )
              : widget,
        ),
      );
    }

    return SingleChildScrollView(
      controller: _paneScroll,
      padding: EdgeInsets.fromLTRB(
        isDesktop ? 28 : 12,
        20,
        isDesktop ? 28 : 12,
        32,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          adminSectionHeader(context, _category.label(l10n), kAdminBarBlue),
          for (final child in children) ...[child, const SizedBox(height: 16)],
        ],
      ),
    );
  }

  Widget _buildResultsPane(
    BuildContext context,
    List<SettingsEntry> entries,
    bool isDesktop,
  ) {
    final l10n = context.flipperL10n;
    final matches = searchSettings(
      entries,
      _query,
      l10n,
      fallback: lookupFlipperAppLocalizations(const Locale('en')),
    );
    return ListView(
      padding: EdgeInsets.fromLTRB(
        isDesktop ? 28 : 12,
        20,
        isDesktop ? 28 : 12,
        32,
      ),
      children: [
        if (matches.isEmpty)
          Container(
            decoration: adminCardDecoration(),
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            alignment: Alignment.center,
            child: Column(
              children: [
                Text(
                  l10n.adminNoSettingMatches(_query),
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: kAdminTitleText,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.settingsSearchNoMatch,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    color: kAdminSubtitleText,
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            decoration: adminCardDecoration(),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < matches.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, thickness: 1, color: kAdminCardBorder),
                  SettingsSearchResultRow(
                    entry: matches[i],
                    onTap: () => _reveal(matches[i]),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  // ── One widget per desktop entry ──────────────────────────────────────

  /// The switch of a toggle entry, or null when it has nothing to show.
  /// Visibility lives in the catalog's `visibleWhen`, so search and the
  /// count agree with what renders. A visible entry without a widget here is
  /// a missing `case`.
  T? _checked<T>(SettingsEntry entry, T? widget) {
    assert(widget != null, 'AdminControl has no widget for ${entry.id}');
    return widget;
  }

  _SettingItem? _toggleItem(BuildContext context, SettingsEntry entry) {
    _SettingItem item(
      String svg,
      Color tint,
      bool value,
      SettingsApply onChanged,
    ) => _SettingItem(
      id: entry.id,
      deprecated: entry.isDeprecated,
      title: entry.title(context.flipperL10n),
      subtitle: entry.subtitle?.call(context.flipperL10n) ?? '',
      svg: svg,
      tint: tint,
      value: value,
      onChanged: (value) =>
          SettingsTelemetry.changedWhenApplied(entry, value, onChanged),
    );

    switch (entry.id) {
      case 'sales.pos_default':
        return item(
          AdminDashboardSvgs.posDefault,
          kAdminBarBlue,
          isPosDefault,
          togglePos,
        );
      case 'sales.orders_default':
        return item(
          AdminDashboardSvgs.ordersDefault,
          const Color(0xFF16A34A),
          isOrdersDefault,
          toggleOrders,
        );
      case 'sales.decimals':
        return item(
          AdminDashboardSvgs.decimalsCurrency,
          const Color(0xFF16A34A),
          settingsService.isCurrencyDecimal,
          toggleCurrencyDecimal,
        );
      case 'sales.price_qty_adjustment':
        return item(
          AdminDashboardSvgs.priceQtyAdjustment,
          kAdminBarRed,
          settingsService.enablePriceQuantityAdjustment,
          togglePriceQuantityAdjustment,
        );
      case 'sales.auto_add_search':
        return item(
          AdminDashboardSvgs.autoAddSearch,
          const Color(0xFFEC4899),
          enableAutoAddSearch,
          toggleAutoAddSearch,
        );
      case 'sales.ticket_review':
        return item(
          AdminDashboardSvgs.leadsCheckmark,
          kAdminBarPurple,
          settingsService.enableTicketReviewWorkflow,
          toggleTicketReviewWorkflow,
        );
      case 'sales.exchange':
        return item(
          AdminDashboardSvgs.leadsDollarCurrency,
          kAdminBarPurple,
          settingsService.enableSaleExchange,
          AdminActions.setSaleExchange,
        );
      case 'sales.own_branches_only':
        return item(
          AdminDashboardSvgs.leadsCheckmark,
          kAdminBarPurple,
          settingsService.showOnlyOwnBranches,
          AdminActions.setShowOnlyOwnBranches,
        );
      case 'money.ebm':
        return item(
          AdminDashboardSvgs.ebm,
          kAdminBarTeal,
          switchToCloudSync,
          (_) => showReInitializeEbmDialog(context),
        );
      case 'money.tax_service':
        return item(
          AdminDashboardSvgs.taxService,
          kAdminBarPurple,
          stopTaxService,
          toggleTaxService,
        );
      case 'data.hydrate':
        return item(
          AdminDashboardSvgs.hydrateData,
          kAdminBarRed,
          forceUPSERT,
          toggleForceUPSERT,
        );
      case 'data.asset_download':
        return item(
          AdminDashboardSvgs.assetDownload,
          kAdminBarBlue,
          filesDownloaded,
          toggleDownload,
        );
      case 'data.user_logging':
        return item(
          AdminDashboardSvgs.userLogging,
          const Color(0xFF6366F1),
          userLoggingEnabled,
          toggleUserLogging,
        );
      case 'data.debug_mode':
        return item(
          AdminDashboardSvgs.debugMode,
          kAdminBarOrange,
          enableDebug,
          enableDebugFunc,
        );
      case 'security.admin_pin':
        return item(
          AdminDashboardSvgs.administratorPin,
          kAdminBarBlue,
          settingsService.isAdminPinEnabled,
          (value) => AdminActions.setAdminPinEnabled(context, value),
        );
    }
    return null;
  }

  /// The card of a link or panel entry, or of a toggle that stands alone.
  Widget? _entryWidget(BuildContext context, SettingsEntry entry) {
    final l10n = context.flipperL10n;
    if (entry.kind == SettingsKind.toggle) {
      final item = _toggleItem(context, entry);
      if (item == null) return null;
      return SwitchSettingsCard(
        title: item.title,
        subtitle: item.subtitle,
        leading: adminLeadingSvg(item.svg, item.tint.withValues(alpha: 0.1)),
        value: item.value,
        onChanged: item.onChanged,
      );
    }

    VoidCallback tracked(VoidCallback onTap) => () {
      SettingsTelemetry.opened(entry);
      onTap();
    };

    Widget card(String svg, Color tint, VoidCallback onTap, {Key? key}) =>
        SettingsCard(
          key: key,
          title: entry.title(l10n),
          subtitle: entry.subtitle?.call(l10n) ?? '',
          leading: adminLeadingSvg(svg, tint.withValues(alpha: 0.1)),
          onTap: tracked(onTap),
        );

    Widget iconCard(
      IconData icon,
      Color tint,
      VoidCallback onTap, {
      Key? key,
    }) => SettingsCard(
      key: key,
      title: entry.title(l10n),
      subtitle: entry.subtitle?.call(l10n) ?? '',
      leading: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: tint),
      ),
      onTap: tracked(onTap),
    );

    /// A card with its own controls, under the entry's title.
    Widget titled(Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        adminSubSectionHeader(entry.title(l10n), kAdminBarBlue),
        const SizedBox(height: 10),
        child,
      ],
    );

    switch (entry.id) {
      case 'account.profile':
        // Daily report recipients have their own entry under Notifications.
        return AdminProfileCard(
          key: _profileCardKey,
          showDailyReportRecipients: false,
        );
      case 'account.users':
        return card(
          AdminDashboardSvgs.userManagement,
          kAdminBarBlue,
          () => showDialog(
            context: context,
            builder: (BuildContext context) => TenantManagement(),
          ),
        );
      case 'account.branches':
        return card(
          AdminDashboardSvgs.branchManagement,
          kAdminBarTeal,
          () => locator<RouterService>().navigateTo(AddBranchRoute()),
        );
      case 'account.language':
        return titled(const LanguageSettingsCard());
      case 'account.switch_to_personal':
        return iconCard(
          Icons.account_balance_wallet_outlined,
          kAdminBarBlue,
          key: const ValueKey('admin-switch-to-personal'),
          () async {
            if (!await AdminActions.verifyAdminPinIfEnabled(context)) return;
            if (!context.mounted) return;
            await confirmAndSwitchAccountMode(
              context,
              ref,
              AccountMode.personal,
            );
          },
        );
      case 'money.tax_settings':
        return card(
          AdminDashboardSvgs.taxSettings,
          kAdminBarOrange,
          () => showDialog(
            context: context,
            builder: (context) =>
                TaxSettingsModal(branchId: ProxyService.box.getBranchId()!),
          ),
        );
      case 'money.system_configuration':
        return iconCard(
          Icons.settings_outlined,
          kAdminBarSlate,
          () => showSystemConfigModal(context),
        );
      case 'money.payment_methods':
        return card(
          AdminDashboardSvgs.paymentMethods,
          kAdminBarPurple,
          () => showPaymentSettingsModal(context),
        );
      case 'sales.online_shop':
        return iconCard(
          Icons.storefront_outlined,
          kAdminBarBlue,
          key: const ValueKey('admin-online-shop'),
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const OnlineShopPage()),
          ),
        );
      case 'service.bar':
        return const BarModeAdminSection();
      case 'service.hotel':
        return const HotelModeAdminSection();
      case 'service.this_device':
        // Collapses to nothing on a branch with no service mode on.
        return const ServiceModeDeviceSection();
      case 'notifications.sms':
        return titled(const SmsNotificationsCard());
      case 'notifications.whatsapp_setup':
        return iconCard(
          Icons.chat_outlined,
          kAdminBarBlue,
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => WhatsAppSetupPage(
                branchId: ref.read(onlineShopBranchIdProvider),
              ),
            ),
          ),
        );
      case 'notifications.sms_bridge':
        return iconCard(
          Icons.sms_outlined,
          kAdminBarBlue,
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SmsBridgePage()),
          ),
        );
      case 'notifications.daily_report_recipients':
        return Container(
          decoration: adminCardDecoration(),
          padding: const EdgeInsets.all(16),
          child: const DailyReportRecipientsSettings(),
        );
      case 'devices.print_delegation':
        return titled(const TransactionDelegationSettings());
      case 'devices.till_hardware':
        // Desktop only; carries its own header.
        return const TillHardwareSection();
      case 'security.reset_admin_pin':
        return card(
          AdminDashboardSvgs.resetAdministratorPin,
          kAdminBarBlue,
          () => AdminActions.resetAdminPin(context),
        );
      case 'receipts.logo':
        return titled(const ReceiptLogoCard());
      case 'danger.cash_reset':
        return iconCard(
          Icons.delete_sweep_outlined,
          kAdminBarRed,
          () => showCashResetDialog(
            context,
            verifyAdmin: AdminActions.verifyAdminPinIfEnabled,
          ),
        );
    }
    return null;
  }
}

class SettingsCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget leading;
  final VoidCallback onTap;
  final Widget? trailing;

  const SettingsCard({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.onTap,
    this.trailing,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: adminCardDecoration(),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                leading,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: GoogleFonts.outfit(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                          color: kAdminTitleText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: GoogleFonts.outfit(
                          fontSize: 13,
                          color: kAdminSubtitleText,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...[trailing!, const SizedBox(width: 8)],
                SvgPicture.string(
                  AdminDashboardSvgs.chevronRight,
                  width: 14,
                  height: 14,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One toggle in the system-settings panel.
class _SettingItem {
  /// The catalog id, so search can scroll to this row.
  final String id;

  /// Shows the "Being removed" tag.
  final bool deprecated;
  final String title;
  final String subtitle;
  final String svg;
  final Color tint;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SettingItem({
    required this.id,
    this.deprecated = false,
    required this.title,
    required this.subtitle,
    required this.svg,
    required this.tint,
    required this.value,
    required this.onChanged,
  });
}

class _SettingsGroup {
  final String title;
  final Color color;
  final List<_SettingItem> items;

  const _SettingsGroup({
    required this.title,
    required this.color,
    required this.items,
  });
}

class _SettingsSearchField extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final bool expand;
  final ValueChanged<String> onChanged;

  const _SettingsSearchField({
    super.key,
    required this.controller,
    this.focusNode,
    required this.hintText,
    required this.onChanged,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: expand ? double.infinity : 220,
      height: 36,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        style: GoogleFonts.outfit(fontSize: 13, color: kAdminTitleText),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          hintText: hintText,
          hintStyle: GoogleFonts.outfit(
            fontSize: 13,
            color: kAdminSubtitleText,
          ),
          prefixIcon: const Icon(
            Icons.search,
            size: 16,
            color: kAdminSubtitleText,
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 34),
          suffixIcon: controller.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 14),
                  color: kAdminSubtitleText,
                  splashRadius: 14,
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: const BorderSide(color: kAdminCardBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: const BorderSide(color: kAdminCardBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: const BorderSide(
              color: PosLayoutBreakpoints.posAccentBlue,
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  final _SettingsGroup group;

  /// The row to flash, if it is in this card.
  final String? highlightId;

  const _SettingsGroupCard({required this.group, this.highlightId});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: adminCardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            color: const Color(0xFFFAFAFB),
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 12,
                  decoration: BoxDecoration(
                    color: group.color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  group.title.toUpperCase(),
                  style: GoogleFonts.outfit(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: kAdminSubtitleText,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: kAdminCardBorder),
          for (var i = 0; i < group.items.length; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.only(left: 52),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: kAdminCardBorder,
                ),
              ),
            _SettingRow(
              item: group.items[i],
              highlighted: group.items[i].id == highlightId,
            ),
          ],
        ],
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  final _SettingItem item;
  final bool highlighted;

  const _SettingRow({required this.item, this.highlighted = false});

  @override
  Widget build(BuildContext context) {
    final entry = settingsEntryById(item.id);
    return Material(
      key: entry == null ? null : GlobalObjectKey(entry),
      color: highlighted
          ? kAdminBarBlue.withValues(alpha: 0.08)
          : Colors.transparent,
      child: InkWell(
        onTap: () => item.onChanged(!item.value),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: item.tint.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: AdminDashboardSvgs.picture(item.svg, size: 15),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: kAdminTitleText,
                            ),
                          ),
                        ),
                        if (item.deprecated) ...[
                          const SizedBox(width: 8),
                          const SettingsDeprecatedTag(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      item.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.outfit(
                        fontSize: 12,
                        color: kAdminSubtitleText,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Transform.scale(
                scale: 0.78,
                child: Switch(
                  value: item.value,
                  onChanged: item.onChanged,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  activeTrackColor: PosLayoutBreakpoints.posAccentBlue,
                  inactiveTrackColor: const Color(0xFFE5E7EB),
                  inactiveThumbColor: Colors.white,
                  activeThumbColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SwitchSettingsCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget leading;
  final bool value;
  final ValueChanged<bool> onChanged;

  const SwitchSettingsCard({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.value,
    required this.onChanged,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: adminCardDecoration(),
      padding: const EdgeInsets.all(16),
      child: AdminSwitchRow(
        title: title,
        subtitle: subtitle,
        leading: leading,
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

/// Whether the desktop screen builds a widget for [entry]. Builds the widget
/// without mounting it; the settings test runs it on every desktop entry, so
/// a catalog entry without a `case` here fails CI instead of rendering
/// nothing.
@visibleForTesting
bool adminControlBuilds(State<AdminControl> state, SettingsEntry entry) {
  final screen = state as _AdminControlState;
  return screen._entryWidget(screen.context, entry) != null;
}
