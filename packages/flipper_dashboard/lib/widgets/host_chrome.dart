import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flutter/material.dart';

/// The app that hosts the POS, when there is one: Books on the web opens the
/// POS inside its own page.
///
/// The host draws no bar of its own above the POS. The POS's own headers
/// carry a [HostExitButton] instead, so the page keeps one top bar and pages
/// pushed over the POS (Settings → WhatsApp Business, SMS Bridge) keep their
/// own single back button. Native apps have no host and nothing changes.
class HostChrome extends InheritedWidget {
  const HostChrome({
    super.key,
    required this.exitLabel,
    required this.onExit,
    required super.child,
  });

  /// Where the exit goes, e.g. "Books".
  final String exitLabel;

  /// Leaves the POS for the host.
  final VoidCallback onExit;

  static HostChrome? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HostChrome>();

  @override
  bool updateShouldNotify(HostChrome oldWidget) =>
      exitLabel != oldWidget.exitLabel || onExit != oldWidget.onExit;
}

/// "← Books" at the start of a POS header, shown only inside a [HostChrome].
class HostExitButton extends StatelessWidget {
  const HostExitButton({super.key, this.trailingGap = 12});

  /// Space after the button, so callers can drop it in a row unchanged.
  final double trailingGap;

  @override
  Widget build(BuildContext context) {
    final host = HostChrome.maybeOf(context);
    if (host == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(right: trailingGap),
      child: Material(
        color: PosTokens.surface,
        shape: const StadiumBorder(side: BorderSide(color: PosTokens.line)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('pos-web-back-to-books'),
          onTap: host.onExit,
          hoverColor: PosTokens.surface2,
          focusColor: PosTokens.blueTint,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.arrow_back, size: 18, color: PosTokens.ink2),
                const SizedBox(width: 6),
                // Ellipsized when a narrow header can't fit it in full.
                Flexible(
                  child: Text(
                    host.exitLabel,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: PosTokens.ink1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
