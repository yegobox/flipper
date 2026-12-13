import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_web/features/apps/app_store_links.dart';
import 'package:flipper_web/features/apps/atlas_downloads.dart';
import 'package:flipper_web/features/login/signin_styles.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String kAppDownloadsHiddenUntilKey =
    'flipper_web.app_downloads_fab_hidden_until.v1';

/// A floating "Get the apps" button in the bottom-right corner of the web
/// app, so everyone who lands here learns Flipper also runs on their computer
/// and phone. It opens a small card with the downloads; "Hide for now" tucks it
/// away for a week. Web only, and never inside the native app.
class AppDownloadsFab extends StatefulWidget {
  const AppDownloadsFab({
    super.key,
    required this.child,
    this.enabled = kIsWeb,
    this.platform,
    this.onOpen,
    this.hideFor = const Duration(days: 7),
  });

  final Widget child;

  /// Off on anything but the web.
  final bool enabled;

  /// The computer to offer Atlas for; the browser's own by default.
  final TargetPlatform? platform;

  /// Opens a link outside the page. Defaults to the browser.
  final ValueChanged<Uri>? onOpen;

  final Duration hideFor;

  @override
  State<AppDownloadsFab> createState() => _AppDownloadsFabState();
}

class _AppDownloadsFabState extends State<AppDownloadsFab> {
  bool _hidden = true; // until the stored preference says otherwise
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final until = prefs.getInt(kAppDownloadsHiddenUntilKey) ?? 0;
      final hidden = DateTime.now().millisecondsSinceEpoch < until;
      if (mounted) setState(() => _hidden = hidden);
    } catch (_) {
      if (mounted) setState(() => _hidden = false);
    }
  }

  Future<void> _hideForNow() async {
    setState(() {
      _hidden = true;
      _open = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        kAppDownloadsHiddenUntilKey,
        DateTime.now().add(widget.hideFor).millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  void _openUrl(String url) {
    final uri = Uri.parse(url);
    final onOpen = widget.onOpen;
    if (onOpen != null) {
      onOpen(uri);
    } else {
      launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final show =
        widget.enabled && !_hidden && AppLauncherHost.maybeOf(context) == null;
    final narrow =
        MediaQuery.sizeOf(context).width < SITokens.desktopBreakpoint;

    // Phones carry a bottom bar; sit above it.
    final bottom = narrow ? 88.0 : 16.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        // The card never grows past the space above the offset, keeping the
        // same 16 px clear at the top; on a short window it scrolls instead.
        final room = (constraints.maxHeight - bottom - 16).clamp(
          0.0,
          double.infinity,
        );
        return Stack(
          children: [
            Positioned.fill(child: widget.child),
            if (show)
              Positioned(
                right: 16,
                bottom: bottom,
                child: _open ? _panel(context, room) : _pill(context),
              ),
          ],
        );
      },
    );
  }

  Widget _pill(BuildContext context) {
    return Material(
      key: const Key('app-downloads-fab'),
      color: PaymentTokens.blue,
      elevation: 6,
      shadowColor: PaymentTokens.blue.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _open = true),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.download_rounded, size: 18, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                context.flipperL10n.appsFabLabel,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _panel(BuildContext context, double maxHeight) {
    final l10n = context.flipperL10n;
    final atlas = AtlasPlatform.of(widget.platform ?? defaultTargetPlatform);

    return Material(
      key: const Key('app-downloads-panel'),
      color: Colors.white,
      elevation: 12,
      borderRadius: BorderRadius.circular(18),
      child: ConstrainedBox(
        constraints: BoxConstraints.tightFor(
          width: 300,
        ).copyWith(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The header stays put so close is always in reach; the rest
              // scrolls when the window is short.
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.appsFabTitle,
                      style: const TextStyle(
                        color: Color(0xFF0B1220),
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('app-downloads-close'),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(() => _open = false),
                  ),
                ],
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Row(
                        key: const Key('app-downloads-computer'),
                        icon: Icons.desktop_windows_outlined,
                        title: l10n.appsFabComputer,
                        subtitle: atlas?.label ?? 'Windows · macOS · Linux',
                        onTap: () => atlas != null
                            ? _openUrl(atlas.url)
                            : context.go('/apps'),
                      ),
                      _Row(
                        key: const Key('app-downloads-android'),
                        icon: Icons.android_rounded,
                        title: l10n.appsFabAndroid,
                        subtitle: 'Google Play',
                        onTap: () => _openUrl(AppStoreLinks.googlePlay),
                      ),
                      _Row(
                        key: const Key('app-downloads-iphone'),
                        icon: Icons.phone_iphone_rounded,
                        title: l10n.appsFabIphone,
                        subtitle: 'App Store',
                        onTap: () => _openUrl(AppStoreLinks.appStore),
                      ),
                      // A Wrap, not a Row: longer translations ("Voir tous les
                      // téléchargements") put the two buttons on two lines instead of
                      // overflowing the card.
                      SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton(
                              key: const Key('app-downloads-all'),
                              onPressed: () => context.go('/apps'),
                              style: TextButton.styleFrom(
                                foregroundColor: PaymentTokens.blue,
                              ),
                              child: Text(l10n.appsFabAll),
                            ),
                            TextButton(
                              key: const Key('app-downloads-hide'),
                              onPressed: _hideForNow,
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF7E8AA0),
                              ),
                              child: Text(l10n.appsFabHide),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: PaymentTokens.blueTint,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 20, color: PaymentTokens.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Color(0xFF0B1220),
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: Color(0xFF7E8AA0),
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.download_rounded,
              size: 18,
              color: Color(0xFF7E8AA0),
            ),
          ],
        ),
      ),
    );
  }
}
