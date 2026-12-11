import 'dart:ui';

import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';

import 'package:flipper_web/features/login/signin_styles.dart';
import 'package:flipper_web/features/module_launcher/all_apps_catalog.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

class AllAppsSheet {
  AllAppsSheet._();

  /// Opens the host's launcher when Books is embedded in the native app, and
  /// this sheet on the web.
  static void open(BuildContext context) {
    final host = AppLauncherHost.maybeOf(context);
    if (host != null) {
      host.onOpenLauncher();
      return;
    }
    show(context);
  }

  static Future<void> show(BuildContext context) {
    final isDesktop =
        MediaQuery.sizeOf(context).width >= SITokens.desktopBreakpoint;
    if (isDesktop) {
      return showGeneralDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierLabel: context.flipperL10n.allApps,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (context, _, __) => const _DesktopAppSwitcher(),
        transitionBuilder: (context, animation, _, child) {
          final t = Curves.easeOutCubic.transform(animation.value);
          return Opacity(opacity: t, child: child);
        },
      );
    }

    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.flipperL10n.allApps,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 320),
      pageBuilder: (context, animation, secondaryAnimation) => const Align(
        alignment: Alignment.bottomCenter,
        child: _AllAppsSheetBody(),
      ),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        return Stack(
          fit: StackFit.expand,
          children: [
            FadeTransition(
              opacity: animation,
              child: GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 2, sigmaY: 2),
                  child: Container(color: const Color(0x6B0B1220)),
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 1),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _AllAppsSheetBody extends StatelessWidget {
  const _AllAppsSheetBody();

  @override
  Widget build(BuildContext context) {
    final sections = webAllAppsCatalog(context.flipperL10n);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.86;

    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF0B1220).withValues(alpha: 0.3),
              offset: const Offset(0, -16),
              blurRadius: 44,
              spreadRadius: -12,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 5,
              decoration: BoxDecoration(
                color: AccountingTokens.lineStrong,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.flipperL10n.allApps,
                          style: AccountingTokens.sans(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          context.flipperL10n.webAppsEverything,
                          style: AccountingTokens.sans(
                            fontSize: 12.5,
                            color: AccountingTokens.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 22 + bottomInset),
                shrinkWrap: true,
                children: [
                  for (var i = 0; i < sections.length; i++) ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(6, i == 0 ? 0 : 16, 6, 12),
                      child: Text(
                        sections[i].label.toUpperCase(),
                        style: AccountingTokens.sans(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AccountingTokens.ink3,
                          letterSpacing: 0.08 * 11,
                        ),
                      ),
                    ),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 4,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 4,
                            childAspectRatio: 0.78,
                          ),
                      itemCount: sections[i].apps.length,
                      itemBuilder: (context, index) {
                        final tile = sections[i].apps[index];
                        return _AppTile(
                          tile: tile,
                          onTap: () {
                            Navigator.of(context).pop();
                            context.go(tile.route);
                          },
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppTile extends StatelessWidget {
  const _AppTile({required this.tile, required this.onTap});

  final AllAppTile tile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // One node per tile for screen readers: a button named after the app.
    return Semantics(
      button: true,
      label: tile.label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    tile.color.withValues(alpha: 0.13),
                    Colors.white,
                  ),
                  borderRadius: BorderRadius.circular(17),
                ),
                child: Icon(tile.icon, color: tile.color, size: 24),
              ),
              const SizedBox(height: 8),
              Text(
                tile.label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AccountingTokens.sans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The desktop launcher: the same centred "Choose your app" switcher the
/// desktop app shows (blurred scrim, brand header, app cards, keyboard hint),
/// so the two read as one product. Only the apps that run on the web are
/// listed; there is no default-app memory here.
class _DesktopAppSwitcher extends StatefulWidget {
  const _DesktopAppSwitcher();

  @override
  State<_DesktopAppSwitcher> createState() => _DesktopAppSwitcherState();
}

class _DesktopAppSwitcherState extends State<_DesktopAppSwitcher> {
  static const _ink1 = Color(0xFF0B1220);
  static const _ink2 = Color(0xFF4A5567);
  static const _ink3 = Color(0xFF7E8AA0);
  static const _ink4 = Color(0xFFAEB8CA);
  static const _line = Color(0xFFE6ECF5);
  static const _surface2 = Color(0xFFF7F9FE);

  int _cursor = 0;

  void _open(AllAppTile tile) {
    Navigator.of(context).pop();
    context.go(tile.route);
  }

  KeyEventResult _onKey(List<AllAppTile> apps, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      _open(apps[_cursor]);
      return KeyEventResult.handled;
    }
    for (var i = 0; i < apps.length && i < 9; i++) {
      if (key == LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i) ||
          key == LogicalKeyboardKey(LogicalKeyboardKey.numpad1.keyId + i)) {
        _open(apps[i]);
        return KeyEventResult.handled;
      }
    }
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final delta = switch (key) {
      LogicalKeyboardKey.tab => shift ? -1 : 1,
      LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    setState(() => _cursor = (_cursor + delta).clamp(0, apps.length - 1));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final apps = [
      for (final section in webAllAppsCatalog(l10n)) ...section.apps,
    ];

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) => _onKey(apps, node, event),
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            behavior: HitTestBehavior.opaque,
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -0.4),
                    radius: 1.2,
                    colors: [
                      _ink1.withValues(alpha: 0.60),
                      _ink1.withValues(alpha: 0.78),
                    ],
                  ),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          Center(
            child: SafeArea(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(26),
                  clipBehavior: Clip.antiAlias,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      border: Border.all(color: _line),
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.white, _surface2],
                        stops: [0.55, 1],
                      ),
                    ),
                    // Scrolls in a short window instead of clipping the
                    // apps; a window it fits in never notices.
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(26, 22, 26, 20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const FlipperBrandBadge(size: 30),
                              const SizedBox(width: 10),
                              const Text(
                                'Flipper',
                                style: TextStyle(
                                  color: _ink1,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const Spacer(),
                              Tooltip(
                                message: MaterialLocalizations.of(
                                  context,
                                ).closeButtonTooltip,
                                child: Material(
                                  color: Colors.white,
                                  shape: const CircleBorder(
                                    side: BorderSide(color: _line),
                                  ),
                                  child: InkWell(
                                    customBorder: const CircleBorder(),
                                    onTap: () => Navigator.of(context).pop(),
                                    child: const SizedBox(
                                      width: 38,
                                      height: 38,
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                        color: _ink2,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 22),
                          Text(
                            l10n.appChoiceTitle,
                            style: const TextStyle(
                              color: _ink1,
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              height: 1.05,
                              letterSpacing: -0.68,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            l10n.appChoiceSubtitle,
                            style: const TextStyle(
                              color: _ink2,
                              fontSize: 15,
                              height: 1.35,
                            ),
                          ),
                          const SizedBox(height: 20),
                          GridView.builder(
                            shrinkWrap: true,
                            padding: EdgeInsets.zero,
                            physics: const NeverScrollableScrollPhysics(),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                  mainAxisExtent: 168,
                                ),
                            itemCount: apps.length,
                            itemBuilder: (context, i) => _SwitcherTile(
                              tile: apps[i],
                              shortcut: '${i + 1}',
                              active: i == _cursor,
                              onHover: () {
                                if (_cursor != i) setState(() => _cursor = i);
                              },
                              onTap: () => _open(apps[i]),
                            ),
                          ),
                          const SizedBox(height: 18),
                          const Divider(height: 1, color: _line),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              const Icon(
                                Icons.keyboard_outlined,
                                size: 16,
                                color: _ink4,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  l10n.appChoiceKeyboardHint,
                                  style: const TextStyle(
                                    color: _ink3,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitcherTile extends StatelessWidget {
  const _SwitcherTile({
    required this.tile,
    required this.shortcut,
    required this.active,
    required this.onHover,
    required this.onTap,
  });

  final AllAppTile tile;
  final String shortcut;
  final bool active;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = tile.color;
    return Semantics(
      button: true,
      label: tile.label,
      onTap: onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onHover(),
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: active
                  ? Color.alphaBlend(
                      accent.withValues(alpha: 0.05),
                      Colors.white,
                    )
                  : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: active
                    ? accent.withValues(alpha: 0.55)
                    : const Color(0xFFE6ECF5),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: active
                      ? accent.withValues(alpha: 0.16)
                      : const Color(0xFF102040).withValues(alpha: 0.05),
                  blurRadius: active ? 20 : 2,
                  offset: Offset(0, active ? 8 : 1),
                  spreadRadius: active ? -6 : 0,
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Color.alphaBlend(
                          accent.withValues(alpha: active ? 0.16 : 0.10),
                          Colors.white,
                        ),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(tile.icon, color: accent, size: 22),
                    ),
                    const Spacer(),
                    Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active
                            ? const Color(0xFFEAF1FE)
                            : const Color(0xFFF7F9FE),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: active
                              ? const Color(0xFF2563EB)
                              : const Color(0xFFE6ECF5),
                        ),
                      ),
                      child: Text(
                        shortcut,
                        style: TextStyle(
                          color: active
                              ? const Color(0xFF2563EB)
                              : const Color(0xFFAEB8CA),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Text(
                  tile.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF0B1220),
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.16,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  tile.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF7E8AA0),
                    fontSize: 12.5,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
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
