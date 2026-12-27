import 'package:flutter/material.dart';

/// Supplies a native app-launcher callback when [AccountingModuleScreen] runs
/// outside GoRouter (e.g. embedded in the Flipper native app).
class AppLauncherHost extends InheritedWidget {
  const AppLauncherHost({
    super.key,
    required this.onOpenLauncher,
    required super.child,
    this.hostProvidesHeader = false,
  });

  final VoidCallback onOpenLauncher;

  /// The host draws the mobile header itself (the Flipper app's CustomAppBar,
  /// with its back button and title), so Books leaves out its own brand row
  /// rather than naming itself twice.
  final bool hostProvidesHeader;

  static AppLauncherHost? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppLauncherHost>();
  }

  /// Whether Books runs inside another app. The sign-in and the chosen business
  /// then belong to that app: signing out or switching from Books would act on
  /// it, and there is no web router to go to afterwards.
  static bool isHosted(BuildContext context) => maybeOf(context) != null;

  @override
  bool updateShouldNotify(AppLauncherHost oldWidget) {
    return onOpenLauncher != oldWidget.onOpenLauncher ||
        hostProvidesHeader != oldWidget.hostProvidesHeader;
  }
}
