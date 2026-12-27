import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, FlipperMessenger;
import 'package:flipper_dashboard/local_mode/turn_on_cloud_sync.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'dart:async';

import 'package:flipper_dashboard/profile.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/payment_verification_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_ui/widgets/payment_verification_button.dart';

import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flutter/material.dart';

Widget SettingLayout({
  required SettingViewModel model,
  required BuildContext context,
}) {
  final _routerService = locator<RouterService>();
  final isDarkMode = Theme.of(context).brightness == Brightness.dark;

  final bgColor = isDarkMode ? Colors.black : const Color(0xFFF2F2F7);
  final cardColor = isDarkMode ? const Color(0xFF1C1C1E) : Colors.white;
  final textColor = isDarkMode ? Colors.white : Colors.black87;
  final dividerColor = isDarkMode ? Colors.grey.shade800 : Colors.grey.shade200;

  final l10n = context.flipperL10n;
  final settingsItems = <_SettingsItem>[
    _SettingsItem(
      icon: FluentIcons.people_add_24_regular,
      iconColor: Colors.white,
      iconBgColor: const Color(0xFF007AFF),
      title: l10n.userManagement,
      onTap: () {
        _routerService.navigateTo(TenantManagementRoute());
      },
    ),
    // Local mode is free forever: it offers opting in to sync instead.
    if (LocalMode.isOn)
      _SettingsItem(
        icon: FluentIcons.cloud_sync_24_regular,
        iconColor: Colors.white,
        iconBgColor: const Color(0xFF007AFF),
        title: l10n.localModeTurnOnSync,
        onTap: () => confirmAndTurnOnCloudSync(context),
      )
    else if (isDesktopOrWeb)
      _SettingsItem(
        icon: FluentIcons.payment_24_regular,
        iconColor: Colors.white,
        iconBgColor: const Color(0xFF34C759),
        title: l10n.checkSubscription,
        onTap: () => _onCheckSubscriptionTap(context),
      ),
  ];

  return Container(
    color: bgColor,
    child: Column(
      children: [
        const SizedBox(height: 24),
        // User Profile Section
        if (model.branch != null)
          Center(
            child: Column(
              children: [
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.1),
                        blurRadius: 15,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: ProfileWidget(
                    branch: model.branch!,
                    sessionActive: true,
                    size: 80,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  model.branch!.name ?? l10n.business,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.settingsManageBusiness,
                  style: TextStyle(
                    fontSize: 14,
                    color: isDarkMode
                        ? Colors.grey.shade400
                        : Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 32),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              _buildSettingsGroup(
                cardColor: cardColor,
                textColor: textColor,
                dividerColor: dividerColor,
                items: settingsItems,
                context: context,
              ),
              const SizedBox(height: 40),
            ],
          ),
        ),
      ],
    ),
  );
}

class _SettingsItem {
  final IconData icon;
  final Color iconColor;
  final Color iconBgColor;
  final String title;
  final VoidCallback onTap;

  _SettingsItem({
    required this.icon,
    required this.iconColor,
    required this.iconBgColor,
    required this.title,
    required this.onTap,
  });
}

Widget _buildSettingsGroup({
  required Color cardColor,
  required Color textColor,
  required Color dividerColor,
  required List<_SettingsItem> items,
  required BuildContext context,
}) {
  return Container(
    decoration: BoxDecoration(
      color: cardColor,
      borderRadius: BorderRadius.circular(16),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withOpacity(0.04),
          blurRadius: 20,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    child: Column(
      children: items.asMap().entries.map((entry) {
        final int index = entry.key;
        final _SettingsItem item = entry.value;

        return Column(
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: item.onTap,
                borderRadius: BorderRadius.vertical(
                  top: index == 0 ? const Radius.circular(16) : Radius.zero,
                  bottom: index == items.length - 1
                      ? const Radius.circular(16)
                      : Radius.zero,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16.0,
                    vertical: 14.0,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: item.iconBgColor,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(item.icon, color: item.iconColor, size: 20),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          item.title,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w400,
                            letterSpacing: -0.3,
                            color: textColor,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Colors.grey.shade400,
                        size: 22,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (index < items.length - 1)
              Padding(
                padding: const EdgeInsets.only(left: 66.0),
                child: Divider(height: 1, thickness: 1, color: dividerColor),
              ),
          ],
        );
      }).toList(),
    ),
  );
}

void _onCheckSubscriptionTap(BuildContext context) {
  final container = ProviderScope.containerOf(context);
  unawaited(() async {
    try {
      final response = await container
          .read(manualPaymentVerificationProvider.notifier)
          .run();
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showFlipperMessage(paymentVerificationResultMessage(response));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showFlipperMessage(
        context.flipperL10n.couldNotCheckSubscription(e.toString()),
        tone: FlipperMessageTone.error,
      );
    }
  }());
}
