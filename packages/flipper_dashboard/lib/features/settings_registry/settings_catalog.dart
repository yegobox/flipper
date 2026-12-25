import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_dashboard/features/bar_mode/bar_mode_settings.dart';
import 'package:flipper_dashboard/features/hotel_mode/hotel_mode_settings.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_dashboard/features/till_hardware_section.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

const _desktop = {SettingsPlatform.desktop};

bool _notLocalMode(_) => !LocalMode.isOn;

/// Every setting Flipper offers, in display order.
///
/// Add a setting here first (see `docs/settings_registry.md`), then give it a
/// widget on each screen it is offered on: `AdminControl` on desktop,
/// `MobileSettingsHub` on a phone. The registry test fails when one side is
/// missing.
final List<SettingsEntry> settingsCatalog = [
  // Account
  SettingsEntry(
    id: 'account.profile',
    category: SettingsCategory.account,
    kind: SettingsKind.panel,
    icon: Icons.person_outline_rounded,
    title: (l) => l.adminProfile,
    subtitle: (l) => l.settingsManageBusiness,
    keywords: (l) => l.settingsKwProfile,
  ),
  SettingsEntry(
    id: 'account.users',
    category: SettingsCategory.account,
    kind: SettingsKind.link,
    icon: Icons.people_outline_rounded,
    title: (l) => l.userManagement,
    subtitle: (l) => l.manageUsersAndPermissions,
    keywords: (l) => l.settingsKwUsers,
    adminOnly: false,
  ),
  SettingsEntry(
    id: 'account.branches',
    category: SettingsCategory.account,
    kind: SettingsKind.link,
    icon: Icons.storefront_outlined,
    title: (l) => l.branchManagement,
    subtitle: (l) => l.manageBranchLocations,
    keywords: (l) => l.settingsKwBranches,
  ),
  SettingsEntry(
    id: 'account.language',
    category: SettingsCategory.account,
    kind: SettingsKind.panel,
    icon: Icons.translate_rounded,
    title: (l) => l.language,
    keywords: (l) => l.settingsKwLanguage,
    adminOnly: false,
  ),
  SettingsEntry(
    id: 'account.switch_to_personal',
    category: SettingsCategory.account,
    kind: SettingsKind.link,
    icon: Icons.account_balance_wallet_outlined,
    title: (l) => l.personalMoneySwitchToPersonal,
    subtitle: (l) => l.signupUseForPersonalHint,
  ),

  // Money: tax, EBM, payments
  SettingsEntry(
    id: 'money.tax_settings',
    category: SettingsCategory.money,
    kind: SettingsKind.link,
    icon: Icons.percent_rounded,
    title: (l) => l.taxSettings,
    subtitle: (l) => l.configureTaxRulesAndRates,
    keywords: (l) => l.settingsKwTax,
  ),
  SettingsEntry(
    id: 'money.system_configuration',
    category: SettingsCategory.money,
    kind: SettingsKind.link,
    icon: Icons.settings_outlined,
    title: (l) => l.configSystemConfiguration,
    keywords: (l) => l.settingsKwSystemConfig,
  ),
  SettingsEntry(
    id: 'money.payment_methods',
    category: SettingsCategory.money,
    kind: SettingsKind.link,
    icon: Icons.credit_card_outlined,
    title: (l) => l.paymentMethods,
    subtitle: (l) => l.managePaymentOptions,
    keywords: (l) => l.settingsKwPayments,
  ),
  SettingsEntry(
    id: 'money.ebm',
    category: SettingsCategory.money,
    kind: SettingsKind.toggle,
    icon: Icons.receipt_outlined,
    title: (l) => l.ebm,
    subtitle: (l) => l.reinitializeEbm,
    group: (l) => l.adminGroupTaxCompliance,
    keywords: (l) => l.settingsKwEbm,
    platforms: _desktop,
    // EBM is unavailable in local mode.
    visibleWhen: _notLocalMode,
  ),
  SettingsEntry(
    id: 'money.tax_service',
    category: SettingsCategory.money,
    kind: SettingsKind.toggle,
    icon: Icons.cloud_sync_outlined,
    title: (l) => l.taxService,
    subtitle: (l) => l.manageTaxServiceStatus,
    group: (l) => l.adminGroupTaxCompliance,
    platforms: _desktop,
    visibleWhen: _notLocalMode,
  ),

  // Sales
  SettingsEntry(
    id: 'sales.pos_default',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.point_of_sale_outlined,
    title: (l) => l.posDefault,
    subtitle: (l) => l.setPosAsDefaultApp,
  ),
  SettingsEntry(
    id: 'sales.orders_default',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.receipt_long_outlined,
    title: (l) => l.ordersDefault,
    subtitle: (l) => l.setOrdersAsDefaultApp,
  ),
  SettingsEntry(
    id: 'sales.decimals',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.exposure_outlined,
    title: (l) => l.decimals,
    subtitle: (l) => l.enableFractionalPricing,
    group: (l) => l.adminGroupSalesPricing,
  ),
  SettingsEntry(
    id: 'sales.price_qty_adjustment',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.swap_vert_rounded,
    title: (l) => l.priceQtyAdjustment,
    subtitle: (l) => l.autoAdjustQtyOnPriceChange,
    group: (l) => l.adminGroupSalesPricing,
  ),
  SettingsEntry(
    id: 'sales.auto_add_search',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.manage_search_rounded,
    title: (l) => l.autoAddSearch,
    subtitle: (l) => l.autoAddItemsWhenOneMatch,
    group: (l) => l.adminGroupSalesPricing,
  ),
  SettingsEntry(
    id: 'sales.ticket_review',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.fact_check_outlined,
    title: (l) => l.ticketReviewAndHandover,
    subtitle: (l) => l.adminTicketReviewSubtitle,
    group: (l) => l.adminGroupWorkflow,
  ),
  SettingsEntry(
    id: 'sales.exchange',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.swap_horiz_rounded,
    title: (l) => l.adminSaleExchangeTitle,
    subtitle: (l) => l.adminSaleExchangeSubtitle,
    group: (l) => l.adminGroupWorkflow,
  ),
  SettingsEntry(
    id: 'sales.own_branches_only',
    category: SettingsCategory.sales,
    kind: SettingsKind.toggle,
    icon: Icons.account_tree_outlined,
    title: (l) => l.adminOwnBranchesOnlyTitle,
    subtitle: (l) => l.adminOwnBranchesOnlySubtitle,
    group: (l) => l.adminGroupWorkflow,
  ),
  SettingsEntry(
    id: 'sales.online_shop',
    category: SettingsCategory.sales,
    kind: SettingsKind.link,
    icon: Icons.storefront_outlined,
    title: (l) => l.onlineShopTitle,
    subtitle: (l) => l.onlineShopSubtitle,
    keywords: (l) => l.settingsKwOnlineShop,
    visibleWhen: (ref) => ref.watch(onlineShopAvailableProvider),
  ),

  // Service modes
  SettingsEntry(
    id: 'service.bar',
    category: SettingsCategory.serviceModes,
    kind: SettingsKind.panel,
    icon: Icons.local_bar_outlined,
    title: (l) => l.barTableServiceTitle,
    keywords: (l) => l.settingsKwBar,
  ),
  SettingsEntry(
    id: 'service.hotel',
    category: SettingsCategory.serviceModes,
    kind: SettingsKind.panel,
    icon: Icons.hotel_outlined,
    title: (l) => l.hotelModeTitle,
    keywords: (l) => l.settingsKwHotel,
  ),
  SettingsEntry(
    id: 'service.this_device',
    category: SettingsCategory.serviceModes,
    kind: SettingsKind.panel,
    icon: Icons.tablet_mac_outlined,
    title: (l) => l.serviceModeWhatTerminalOpens,
    platforms: _desktop,
    visibleWhen: (_) => BarModeSettings.enabled || HotelModeSettings.enabled,
  ),

  // Notifications
  SettingsEntry(
    id: 'notifications.sms',
    category: SettingsCategory.notifications,
    kind: SettingsKind.panel,
    icon: Icons.sms_outlined,
    title: (l) => l.smsNotifications,
    subtitle: (l) => l.receiveSmsNotificationsForOrders,
  ),
  SettingsEntry(
    id: 'notifications.whatsapp_setup',
    category: SettingsCategory.notifications,
    kind: SettingsKind.link,
    icon: Icons.chat_outlined,
    title: (l) => l.waSetupTitle,
    subtitle: (l) => l.waSetupSubtitle,
    keywords: (l) => l.settingsKwWhatsApp,
    visibleWhen: (ref) => ref.watch(whatsAppSetupAvailableProvider),
  ),
  SettingsEntry(
    id: 'notifications.sms_bridge',
    category: SettingsCategory.notifications,
    kind: SettingsKind.link,
    icon: Icons.phonelink_ring_outlined,
    title: (l) => l.smsBridgeTitle,
    subtitle: (l) => l.smsBridgeSubtitle,
    keywords: (l) => l.settingsKwSmsBridge,
  ),
  SettingsEntry(
    id: 'notifications.daily_report_recipients',
    category: SettingsCategory.notifications,
    kind: SettingsKind.panel,
    icon: Icons.mail_outline_rounded,
    title: (l) => l.dailyReportRecipientsTitle,
    keywords: (l) => l.settingsKwDailyReport,
  ),

  // Devices
  SettingsEntry(
    id: 'devices.print_delegation',
    category: SettingsCategory.devices,
    kind: SettingsKind.panel,
    icon: Icons.print_outlined,
    title: (l) => l.printDelegationTitle,
    keywords: (l) => l.settingsKwPrintDelegation,
    // Nothing leaves this device in local mode.
    visibleWhen: _notLocalMode,
  ),
  SettingsEntry(
    id: 'devices.till_hardware',
    category: SettingsCategory.devices,
    kind: SettingsKind.panel,
    icon: Icons.point_of_sale_rounded,
    title: (l) => l.tillHardwareTitle,
    subtitle: (l) => l.tillHardwareSubtitle,
    keywords: (l) => l.settingsKwTillHardware,
    platforms: _desktop,
    visibleWhen: (_) => TillHardwareSection.isAvailable,
  ),

  // Security
  SettingsEntry(
    id: 'security.admin_pin',
    category: SettingsCategory.security,
    kind: SettingsKind.toggle,
    icon: Icons.lock_outline_rounded,
    title: (l) => l.administratorPin,
    subtitle: (l) => l.adminPinSubtitle,
    keywords: (l) => l.settingsKwAdminPin,
  ),
  SettingsEntry(
    id: 'security.reset_admin_pin',
    category: SettingsCategory.security,
    kind: SettingsKind.link,
    icon: Icons.password_rounded,
    title: (l) => l.resetAdministratorPin,
    subtitle: (l) => l.updateHighSecurityPin,
    keywords: (l) => l.settingsKwAdminPin,
    visibleWhen: (_) => locator<SettingsService>().isAdminPinEnabled,
  ),

  // Receipts
  SettingsEntry(
    id: 'receipts.logo',
    category: SettingsCategory.receipts,
    kind: SettingsKind.panel,
    icon: Icons.image_outlined,
    title: (l) => l.adminReceiptLogo,
    keywords: (l) => l.settingsKwReceiptLogo,
  ),

  // Data & sync, diagnostics (desktop tools)
  SettingsEntry(
    id: 'data.hydrate',
    category: SettingsCategory.data,
    kind: SettingsKind.toggle,
    icon: Icons.cloud_download_outlined,
    title: (l) => l.hydrateData,
    subtitle: (l) => l.refreshAllLocalData,
    group: (l) => l.adminGroupDataSync,
    platforms: _desktop,
  ),
  SettingsEntry(
    id: 'data.asset_download',
    category: SettingsCategory.data,
    kind: SettingsKind.toggle,
    icon: Icons.image_search_outlined,
    title: (l) => l.assetDownload,
    subtitle: (l) => l.manageImageDownloads,
    group: (l) => l.adminGroupDataSync,
    platforms: _desktop,
  ),
  SettingsEntry(
    id: 'data.user_logging',
    category: SettingsCategory.data,
    kind: SettingsKind.toggle,
    icon: Icons.bug_report_outlined,
    title: (l) => l.userLogging,
    subtitle: (l) => l.enableExtensiveUserLogging,
    group: (l) => l.adminGroupDiagnostics,
    platforms: _desktop,
  ),
  SettingsEntry(
    id: 'data.debug_mode',
    category: SettingsCategory.data,
    kind: SettingsKind.toggle,
    icon: Icons.developer_mode_outlined,
    title: (l) => l.debugMode,
    subtitle: (l) => l.enableDebuggingFeatures,
    group: (l) => l.adminGroupDiagnostics,
    platforms: _desktop,
    visibleWhen: (_) => kDebugMode,
  ),

  // Danger zone
  SettingsEntry(
    id: 'danger.cash_reset',
    category: SettingsCategory.danger,
    kind: SettingsKind.link,
    icon: Icons.delete_outline_rounded,
    title: (l) => l.cashResetTitle,
    subtitle: (l) => l.cashResetSubtitle,
    keywords: (l) => l.settingsKwCashReset,
    destructive: true,
  ),
];

/// Replaces the catalog in tests (e.g. to mark an entry deprecated). Always
/// null in the app.
@visibleForTesting
List<SettingsEntry>? debugSettingsCatalogOverride;

/// The catalog the settings screens read.
List<SettingsEntry> get activeSettingsCatalog =>
    debugSettingsCatalogOverride ?? settingsCatalog;

/// The catalog entry with [id], or null.
SettingsEntry? settingsEntryById(String id) {
  for (final entry in activeSettingsCatalog) {
    if (entry.id == id) return entry;
  }
  return null;
}
