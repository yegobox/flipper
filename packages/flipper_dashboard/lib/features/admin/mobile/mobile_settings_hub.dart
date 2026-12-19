import 'package:flipper_dashboard/TaxSettingsModal.dart';
import 'package:flipper_dashboard/features/admin/mobile/settings_list.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_actions.dart';
import 'package:flipper_dashboard/features/admin/sections/admin_profile_card.dart';
import 'package:flipper_dashboard/features/admin/sections/receipt_logo_card.dart';
import 'package:flipper_dashboard/features/admin/sections/sms_notifications_card.dart';
import 'package:flipper_dashboard/features/admin/widgets/cash_reset_dialog.dart';
import 'package:flipper_dashboard/features/admin/widgets/language_settings_card.dart';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_dashboard/features/admin/widgets/sms_bridge_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_mode_admin_section.dart';
import 'package:flipper_dashboard/features/config/widgets/system_config_modal.dart';
import 'package:flipper_dashboard/features/daily_report_recipients/daily_report_recipients_settings.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_mode_admin_section.dart';
import 'package:flipper_dashboard/features/personal_finance/personal_mode_switch.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_catalog.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_search.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_telemetry.dart';
import 'package:flipper_dashboard/modals/_isBranchEnableForPayment.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/dashboard_app_access.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/account_mode/account_mode.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:stacked_services/stacked_services.dart';

/// Settings on a phone: one quiet grouped list, built from [settingsCatalog].
///
/// Admins (the same check as the desktop gear) get every phone setting of the
/// catalog. Till hardware, the service-mode device picker and the data-sync /
/// diagnostics tools are desktop-only entries. Everyone else gets the entries
/// marked `adminOnly: false`. A search field at the top finds any of them,
/// including the toggles that sit on a group page.
class MobileSettingsHub extends ConsumerStatefulWidget {
  const MobileSettingsHub({
    super.key,
    this.branchName,
    this.branchId,
    this.userId,
  });

  /// Shown in the header card; the branch the user is in.
  final String? branchName;

  /// The branch whose tax settings the Tax row opens.
  final String? branchId;

  /// Defaults to the signed-in user. Tests pass one.
  final String? userId;

  @override
  ConsumerState<MobileSettingsHub> createState() => _MobileSettingsHubState();
}

class _MobileSettingsHubState extends ConsumerState<MobileSettingsHub> {
  final _settings = locator<SettingsService>();
  final _searchController = TextEditingController();
  final _searchReporter = SettingsSearchReporter(surface: 'phone');
  String _query = '';

  @override
  void initState() {
    super.initState();
    // Entry visibility (Reset admin PIN) reads the settings, so the filter
    // in build reruns when they change, not only the rows.
    _settings.addListener(_onSettingsChanged);
    _settings.getAdminPinToggleState();
    _settings.getPriceQuantityAdjustmentToggleState();
    _settings.getCurrencyDecimalToggleState();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _searchController.dispose();
    _searchReporter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userId = widget.userId ?? currentDashboardUserId();
    final isAdmin = userId.isEmpty
        ? false
        : ref
                  .watch(
                    isAdminProvider(userId, featureName: AppFeature.Settings),
                  )
                  .value ??
              false;
    final entries = activeSettingsCatalog
        .where(
          (e) =>
              e.platforms.contains(SettingsPlatform.phone) &&
              !e.isDeprecated &&
              (isAdmin || !e.adminOnly) &&
              e.isVisible(ref),
        )
        .toList();

    return ColoredBox(
      color: MposTokens.bg,
      child: ListenableBuilder(
        listenable: _settings,
        builder: (context, _) {
          final rows = _PhoneSettingRows(
            context: context,
            ref: ref,
            branchId: widget.branchId,
            refresh: () {
              if (mounted) setState(() {});
            },
          );
          // Only what this phone draws: a row can drop out (no branch for
          // Tax settings), and the count and search must not see it.
          final shown = [
            for (final e in entries)
              if (rows.build(e) != null) e,
          ];
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              _HeaderCard(branchName: widget.branchName),
              const SizedBox(height: 16),
              _SearchField(
                controller: _searchController,
                count: shown.length,
                onChanged: (value) {
                  setState(() => _query = value.trim());
                  _searchReporter.onQuery(
                    value,
                    searchSettings(
                      shown,
                      value,
                      context.flipperL10n,
                      fallback: lookupFlipperAppLocalizations(
                        const Locale('en'),
                      ),
                    ).length,
                  );
                },
              ),
              const SizedBox(height: 24),
              ...(_query.isEmpty
                      ? _browse(context, shown, rows)
                      : _results(context, shown, rows))
                  .expand((g) => [g, const SizedBox(height: 24)]),
            ],
          );
        },
      ),
    );
  }

  /// One group per category. Toggles that share a sub-group (e.g. "Sales &
  /// pricing") fold into one row that opens their own page.
  List<Widget> _browse(
    BuildContext context,
    List<SettingsEntry> entries,
    _PhoneSettingRows rows,
  ) {
    final l10n = context.flipperL10n;
    final groups = <Widget>[];
    for (final category in SettingsCategory.values) {
      final inCategory = entries.where((e) => e.category == category);
      final children = <Widget>[];
      final folded = <String>{};
      for (final entry in inCategory) {
        if (entry.group != null && entry.kind == SettingsKind.toggle) {
          final label = entry.group!(l10n);
          if (!folded.add(label)) continue;
          final members = inCategory
              .where(
                (e) =>
                    e.kind == SettingsKind.toggle &&
                    e.group?.call(l10n) == label,
              )
              .toList();
          children.add(
            SettingsRow(
              key: ValueKey('settings-group-${entry.id}'),
              icon: Icons.tune_rounded,
              title: label,
              onTap: () => SettingsSubpage.push(
                context,
                title: label,
                child: _TogglePage(entries: members, branchId: widget.branchId),
              ),
            ),
          );
          continue;
        }
        final row = rows.build(entry);
        if (row != null) children.add(row);
      }
      if (children.isEmpty) continue;
      groups.add(
        SettingsGroup(label: category.label(l10n), children: children),
      );
    }
    return groups;
  }

  /// Matches, best first, grouped under their category.
  List<Widget> _results(
    BuildContext context,
    List<SettingsEntry> entries,
    _PhoneSettingRows rows,
  ) {
    final l10n = context.flipperL10n;
    final matches = searchSettings(
      entries,
      _query,
      l10n,
      fallback: lookupFlipperAppLocalizations(const Locale('en')),
    );
    final byCategory = <SettingsCategory, List<Widget>>{};
    for (final entry in matches) {
      final row = rows.build(entry);
      if (row == null) continue;
      byCategory.putIfAbsent(entry.category, () => []).add(row);
    }
    if (byCategory.isEmpty) {
      return [
        _NoMatch(
          title: l10n.adminNoSettingMatches(_query),
          hint: l10n.settingsSearchNoMatch,
        ),
      ];
    }
    return [
      for (final MapEntry(key: category, value: children) in byCategory.entries)
        SettingsGroup(label: category.label(l10n), children: children),
    ];
  }
}

/// The phone widget of each phone entry in [settingsCatalog].
///
/// [build] returns null when a setting has nothing to show right now (Reset
/// PIN while the PIN is off). The registry test checks that every phone entry
/// has a row here.
class _PhoneSettingRows {
  _PhoneSettingRows({
    required this.context,
    required this.ref,
    required this.branchId,
    required this.refresh,
  });

  final BuildContext context;
  final WidgetRef ref;
  final String? branchId;

  /// Rebuilds after a toggle stored outside [SettingsService].
  final VoidCallback refresh;

  SettingsService get _settings => locator<SettingsService>();

  void _open(String title, Widget child) =>
      SettingsSubpage.push(context, title: title, child: child);

  Widget? build(SettingsEntry entry) {
    final l10n = context.flipperL10n;
    final title = entry.title(l10n);
    final subtitle = entry.subtitle?.call(l10n);

    // [onChanged] may return a Future; `false` means the change was declined
    // (e.g. PIN verification cancelled), so nothing is reported.
    SettingsSwitchRow toggle(bool value, SettingsApply onChanged) =>
        SettingsSwitchRow(
          key: ValueKey('setting-${entry.id}'),
          icon: entry.icon,
          title: title,
          subtitle: subtitle,
          value: value,
          onChanged: (value) =>
              SettingsTelemetry.changedWhenApplied(entry, value, onChanged),
        );

    SettingsRow link(VoidCallback onTap, {Key? key}) => SettingsRow(
      key: key ?? ValueKey('setting-${entry.id}'),
      icon: entry.icon,
      title: title,
      destructive: entry.destructive,
      onTap: () {
        SettingsTelemetry.opened(entry);
        onTap();
      },
    );

    SettingsRow page(Widget child, {Key? key}) =>
        link(() => _open(title, child), key: key);

    switch (entry.id) {
      case 'account.profile':
        return page(
          const AdminProfileCard(quiet: true, showDailyReportRecipients: false),
        );
      case 'account.users':
        return link(
          () => locator<RouterService>().navigateTo(TenantManagementRoute()),
        );
      case 'account.branches':
        return link(
          () => locator<RouterService>().navigateTo(AddBranchRoute()),
        );
      case 'account.language':
        return page(const LanguageSettingsCard());
      case 'account.switch_to_personal':
        return link(
          key: const ValueKey('settings-switch-to-personal'),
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
        if (branchId == null) return null;
        return link(
          () => showDialog<void>(
            context: context,
            builder: (_) => TaxSettingsModal(branchId: branchId!),
          ),
        );
      case 'money.system_configuration':
        // The tax server and data connector URLs, bhfId and MRC.
        return link(
          key: const ValueKey('settings-system-configuration'),
          () => showSystemConfigModal(context),
        );
      case 'money.payment_methods':
        return link(() => showPaymentSettingsModal(context));
      case 'sales.pos_default':
        return toggle(AdminActions.defaultApps().pos, (value) {
          AdminActions.setPosDefault(value);
          refresh();
        });
      case 'sales.orders_default':
        return toggle(AdminActions.defaultApps().orders, (value) {
          AdminActions.setOrdersDefault(value);
          refresh();
        });
      case 'sales.decimals':
        return toggle(
          _settings.isCurrencyDecimal,
          AdminActions.setCurrencyDecimal,
        );
      case 'sales.price_qty_adjustment':
        return toggle(
          _settings.enablePriceQuantityAdjustment,
          AdminActions.setPriceQuantityAdjustment,
        );
      case 'sales.auto_add_search':
        return toggle(AdminActions.autoAddSearch(), (value) async {
          await AdminActions.setAutoAddSearch(value);
          refresh();
        });
      case 'sales.ticket_review':
        return toggle(
          _settings.enableTicketReviewWorkflow,
          AdminActions.setTicketReviewWorkflow,
        );
      case 'sales.exchange':
        return toggle(
          _settings.enableSaleExchange,
          AdminActions.setSaleExchange,
        );
      case 'sales.own_branches_only':
        return toggle(
          _settings.showOnlyOwnBranches,
          AdminActions.setShowOnlyOwnBranches,
        );
      case 'sales.online_shop':
        return link(
          key: const ValueKey('settings-online-shop'),
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const OnlineShopPage()),
          ),
        );
      case 'service.bar':
        return page(const BarModeAdminSection());
      case 'service.hotel':
        return page(const HotelModeAdminSection());
      case 'notifications.sms':
        return page(const SmsNotificationsCard(compact: true));
      case 'notifications.whatsapp_setup':
        return link(
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => WhatsAppSetupPage(
                branchId: ref.read(onlineShopBranchIdProvider),
              ),
            ),
          ),
        );
      case 'notifications.sms_bridge':
        return link(
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SmsBridgePage()),
          ),
        );
      case 'notifications.daily_report_recipients':
        return page(const DailyReportRecipientsSettings());
      case 'devices.print_delegation':
        return page(const TransactionDelegationSettings());
      case 'security.admin_pin':
        return toggle(
          _settings.isAdminPinEnabled,
          (value) => AdminActions.setAdminPinEnabled(context, value),
        );
      case 'security.reset_admin_pin':
        if (!_settings.isAdminPinEnabled) return null;
        return link(() => AdminActions.resetAdminPin(context));
      case 'receipts.logo':
        return page(const ReceiptLogoCard(compact: true));
      case 'danger.cash_reset':
        return link(
          key: const ValueKey('settings-clear-cash-book'),
          () => showCashResetSheet(
            context,
            verifyAdmin: AdminActions.verifyAdminPinIfEnabled,
          ),
        );
    }
    return null;
  }

  /// Ids [build] knows, for the registry test.
  static const Set<String> ids = {
    'account.profile',
    'account.users',
    'account.branches',
    'account.language',
    'account.switch_to_personal',
    'money.tax_settings',
    'money.system_configuration',
    'money.payment_methods',
    'sales.pos_default',
    'sales.orders_default',
    'sales.decimals',
    'sales.price_qty_adjustment',
    'sales.auto_add_search',
    'sales.ticket_review',
    'sales.exchange',
    'sales.own_branches_only',
    'sales.online_shop',
    'service.bar',
    'service.hotel',
    'notifications.sms',
    'notifications.whatsapp_setup',
    'notifications.sms_bridge',
    'notifications.daily_report_recipients',
    'devices.print_delegation',
    'security.admin_pin',
    'security.reset_admin_pin',
    'receipts.logo',
    'danger.cash_reset',
  };
}

/// Ids the phone hub has a row for. The registry test compares them with the
/// catalog's phone entries.
@visibleForTesting
Set<String> get mobileSettingsHubIds => _PhoneSettingRows.ids;

/// The toggles of one sub-group ("Sales & pricing", "Workflow") on a page.
class _TogglePage extends ConsumerStatefulWidget {
  const _TogglePage({required this.entries, this.branchId});

  final List<SettingsEntry> entries;
  final String? branchId;

  @override
  ConsumerState<_TogglePage> createState() => _TogglePageState();
}

class _TogglePageState extends ConsumerState<_TogglePage> {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: locator<SettingsService>(),
      builder: (context, _) {
        final rows = _PhoneSettingRows(
          context: context,
          ref: ref,
          branchId: widget.branchId,
          refresh: () {
            if (mounted) setState(() {});
          },
        );
        return SettingsGroup(
          children: [for (final entry in widget.entries) ?rows.build(entry)],
        );
      },
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.count,
    required this.onChanged,
  });

  final TextEditingController controller;
  final int count;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: const ValueKey('settings-search'),
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      style: const TextStyle(fontSize: 15, color: PosTokens.ink1),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: PosTokens.surface,
        hintText: context.flipperL10n.adminSearchSettings(count),
        hintStyle: const TextStyle(fontSize: 15, color: PosTokens.ink3),
        prefixIcon: const Icon(Icons.search, size: 20, color: PosTokens.ink3),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: context.flipperL10n.close,
                  icon: const Icon(Icons.close, size: 18),
                  color: PosTokens.ink3,
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MposTokens.radiusMd),
          borderSide: const BorderSide(color: PosTokens.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MposTokens.radiusMd),
          borderSide: const BorderSide(color: PosTokens.line),
        ),
      ),
    );
  }
}

class _NoMatch extends StatelessWidget {
  const _NoMatch({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
      child: Column(
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: PosTokens.ink1,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13.5, color: PosTokens.ink3),
          ),
        ],
      ),
    );
  }
}

/// Business / branch summary at the top of the list. Plain on purpose: no
/// avatar, no colour.
class _HeaderCard extends StatelessWidget {
  const _HeaderCard({this.branchName});

  final String? branchName;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: PosTokens.surface,
        borderRadius: BorderRadius.circular(MposTokens.radiusMd),
        border: Border.all(color: PosTokens.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (branchName?.trim().isNotEmpty ?? false)
                  ? branchName!.trim()
                  : l10n.business,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: PosTokens.ink1,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.settingsManageBusiness,
              style: const TextStyle(fontSize: 13.5, color: PosTokens.ink3),
            ),
          ],
        ),
      ),
    );
  }
}
