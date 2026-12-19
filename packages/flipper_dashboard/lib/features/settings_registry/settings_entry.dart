import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// A piece of text read from the current locale's strings.
typedef SettingsText = String Function(FlipperAppLocalizations l10n);

/// Where a setting lives in the Settings tree. The order here is the order of
/// the desktop sidebar and of the phone list.
enum SettingsCategory {
  account(Icons.person_outline_rounded),
  money(Icons.account_balance_outlined),
  sales(Icons.point_of_sale_outlined),
  serviceModes(Icons.room_service_outlined),
  notifications(Icons.notifications_none_rounded),
  devices(Icons.devices_other_outlined),
  security(Icons.lock_outline_rounded),
  receipts(Icons.receipt_long_outlined),
  data(Icons.sync_outlined),
  danger(Icons.warning_amber_rounded);

  const SettingsCategory(this.icon);

  final IconData icon;

  String label(FlipperAppLocalizations l10n) => switch (this) {
    account => l10n.account,
    money => l10n.settingsGroupMoney,
    sales => l10n.sales,
    serviceModes => l10n.settingsGroupServiceModes,
    notifications => l10n.settingsGroupNotifications,
    devices => l10n.settingsGroupDevices,
    security => l10n.security,
    receipts => l10n.settingsGroupReceipts,
    data => l10n.adminGroupDataSync,
    danger => l10n.cashResetSectionTitle,
  };
}

/// The screens a setting is offered on.
enum SettingsPlatform { desktop, phone }

const Set<SettingsPlatform> kAllSettingsPlatforms = {
  SettingsPlatform.desktop,
  SettingsPlatform.phone,
};

/// How a setting is shown.
enum SettingsKind {
  /// One switch.
  toggle,

  /// A row that opens a page, dialog or route.
  link,

  /// A card with its own controls, embedded on desktop and opened as a
  /// sub-page on a phone.
  panel,
}

/// A setting on its way out. The registry test fails once [removeAfter] has
/// passed, so the removal PR cannot be forgotten.
@immutable
class SettingsDeprecation {
  const SettingsDeprecation({
    required this.since,
    required this.removeAfter,
    required this.reason,
  });

  final DateTime since;
  final DateTime removeAfter;

  /// Why it goes, for the person who removes it.
  final String reason;
}

/// One setting in the catalog ([settingsCatalog]).
///
/// The entry holds what Settings needs to list, search and gate the setting.
/// Each screen keeps its own `id → widget` map, so a setting's controls and
/// actions stay where they are.
@immutable
class SettingsEntry {
  const SettingsEntry({
    required this.id,
    required this.category,
    required this.kind,
    required this.icon,
    required this.title,
    this.subtitle,
    this.group,
    this.keywords,
    this.platforms = kAllSettingsPlatforms,
    this.adminOnly = true,
    this.visibleWhen,
    this.destructive = false,
    this.deprecation,
  });

  /// Stable id, `<category>.<name>`. Analytics and deep links use it, so
  /// never rename one.
  final String id;
  final SettingsCategory category;
  final SettingsKind kind;
  final IconData icon;
  final SettingsText title;
  final SettingsText? subtitle;

  /// A sub-heading inside the category, e.g. "Sales & pricing".
  final SettingsText? group;

  /// Comma-separated words people search with that the title does not
  /// contain, e.g. "VAT, RRA" for Tax settings.
  final SettingsText? keywords;

  final Set<SettingsPlatform> platforms;

  /// False for the few settings every user may open (users, language).
  final bool adminOnly;

  /// Extra gate (local mode, a provider, a debug build). Null means shown.
  final bool Function(WidgetRef ref)? visibleWhen;

  final bool destructive;
  final SettingsDeprecation? deprecation;

  bool get isDeprecated => deprecation != null;

  bool isVisible(WidgetRef ref) => visibleWhen?.call(ref) ?? true;

  /// This entry, on its way out.
  SettingsEntry deprecated(SettingsDeprecation deprecation) => SettingsEntry(
    id: id,
    category: category,
    kind: kind,
    icon: icon,
    title: title,
    subtitle: subtitle,
    group: group,
    keywords: keywords,
    platforms: platforms,
    adminOnly: adminOnly,
    visibleWhen: visibleWhen,
    destructive: destructive,
    deprecation: deprecation,
  );

  /// "Sales › Sales & pricing", for search results.
  String breadcrumb(FlipperAppLocalizations l10n) {
    final parts = [category.label(l10n), if (group != null) group!(l10n)];
    return parts.join(' › ');
  }

  @override
  String toString() => 'SettingsEntry($id)';
}
