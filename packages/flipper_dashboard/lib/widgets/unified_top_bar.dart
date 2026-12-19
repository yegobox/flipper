import 'package:flipper_dashboard/app_choice_dialog.dart';
import 'package:flipper_dashboard/widgets/host_chrome.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_routing/app.dialogs.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_icon.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_dashboard/dashboard_shell.dart';
import 'package:flipper_dashboard/notice.dart';
import 'package:flipper_dashboard/ribbon.dart';
import 'package:flipper_dashboard/widgets/connected_peers_widget.dart';
import 'package:flipper_dashboard/widgets/pos_desktop_top_leading.dart';
import 'package:flipper_dashboard/widgets/pos_top_bar_widgets.dart';
import 'package:flipper_dashboard/widgets/user_info_widget.dart';
import 'package:flipper_models/providers/notice_provider.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/notice.model.dart';

/// Desktop top bar: ribbon nav + account controls on every page.
/// The shell ([DashboardLayout]) draws the logo column so this row aligns with
/// the sidebar logo on every page. Product search lives in [ProductView], not here.
class UnifiedTopBar extends ConsumerWidget {
  const UnifiedTopBar({Key? key}) : super(key: key);

  Widget _posNoticeBell(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(noticesProvider);
    final notices = notice.value ?? <Notice>[];
    final count = notices.length;

    return PosTopCircleIconButton(
      iconName: 'bell',
      tooltip: context.flipperL10n.topBarNotifications,
      badge: count > 0 ? count.toString() : null,
      onPressed: () => handleNoticeClick(context),
    );
  }

  Widget _appLauncherButton(BuildContext context) {
    final tooltip = context.flipperL10n.chooseDefaultApp;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('pos-topbar-apps'),
          customBorder: const CircleBorder(),
          hoverColor: PosTokens.surface2,
          focusColor: PosTokens.blueTint,
          onTap: () => showAppChoiceDialog(
            dialogService: locator<DialogService>(),
            variant: DialogType.appChoice,
            title: context.flipperL10n.chooseYourDefaultApp,
          ),
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: AppLauncherIcon(color: PosTokens.ink2, size: 18),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedPage = ref.watch(selectedPageProvider);
    final isInventoryShell = selectedPage == DashboardPage.inventory;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // "← Books" inside Books on the web, then the POS title. They get
          // what the controls leave, the title shrinking first and then the
          // exit's label, so the row fits at 600 px in every language.
          Expanded(
            child: LayoutBuilder(
              builder: (context, slot) => Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: slot.maxWidth),
                    child: const HostExitButton(),
                  ),
                  if (isInventoryShell)
                    const Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: PosDesktopTopLeading(),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const IconRow(),
          _posNoticeBell(context, ref),
          const ConnectedPeersWidget(handoffTopBarStyle: true),
          _appLauncherButton(context),
          const UserInfoWidget(handoffTopBarStyle: true),
        ],
      ),
    );
  }
}
