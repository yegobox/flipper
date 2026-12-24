import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Picks the phone or the desktop dashboard by the width the screen has now.
///
/// A foldable crosses [PosLayoutBreakpoints.mobileLayoutMaxWidth] when it
/// opens or closes, so on Android this switch happens mid-sale. [mobile] and
/// [desktop] are separate trees and the one left behind is disposed: keep
/// sale state (cart, ticket, search text) above this widget, in providers or
/// in the caller. Google Play's adaptive quality Tier 3 checks that a fold
/// loses nothing.
///
/// The desktop shell was made for Windows and macOS, which draw no system
/// bars over the app. A phone or tablet runs edge-to-edge, so there the shell
/// sits inside a [SafeArea]; on desktop and web the tree is unchanged.
class AdaptiveDashboardShell extends StatelessWidget {
  const AdaptiveDashboardShell({
    super.key,
    required this.mobile,
    required this.desktop,
  });

  final WidgetBuilder mobile;
  final WidgetBuilder desktop;

  /// Whether the desktop shell must keep clear of the status and navigation
  /// bars: Android and iOS, never desktop or web.
  static bool get padsSystemBars =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Constraints are not known yet on the first frame of some hosts.
        if (constraints.maxWidth == 0 || constraints.maxHeight == 0) {
          return const SizedBox.shrink();
        }
        if (constraints.maxWidth < PosLayoutBreakpoints.mobileLayoutMaxWidth) {
          return mobile(context);
        }
        final shell = desktop(context);
        return padsSystemBars ? SafeArea(child: shell) : shell;
      },
    );
  }
}
