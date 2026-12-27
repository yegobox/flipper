import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../tokens/pos_tokens.dart';

import 'flipper_button.dart';

/// What a message is about; sets its icon and ink.
enum FlipperMessageTone { success, error, warning, info }

/// How a message's button looks: brand blue, plain (Cancel) or red (Delete).
enum FlipperMessageActionKind { primary, plain, danger }

/// A button on a [FlipperMessageCard]. A null [onPressed] disables it.
class FlipperMessageAction {
  const FlipperMessageAction({
    required this.label,
    required this.onPressed,
    this.key,
    this.kind = FlipperMessageActionKind.primary,
  });

  final String label;
  final VoidCallback? onPressed;
  final Key? key;
  final FlipperMessageActionKind kind;
}

/// Where messages sit, shared by snackbars and overlay messages: bottom left
/// on a computer, so Pay at the bottom right stays free, and across the
/// bottom on a phone.
abstract final class FlipperMessageLayout {
  static const double maxWidth = 380;
  static const double sideGap = 16;
  static const double _phoneBelow = 600;

  /// A SnackBar clips to its box, so the shadow above the card needs margin.
  static const double _shadowRoom = 12;

  /// Height already taken in the computer corner by cards that stay there
  /// (receipts sent to another computer). Messages open above it.
  static final ValueNotifier<double> reservedHeight = ValueNotifier(0);

  static bool isPhone(double width) => width < _phoneBelow;

  /// Width of the card when [inside] pixels are left between the side gaps.
  static double _cardWidth(double inside) =>
      _isPhoneInside(inside) ? inside : math.min(inside, maxWidth);

  static bool _isPhoneInside(double inside) => isPhone(inside + 2 * sideGap);
}

/// Limits the SnackBar, which spans its Scaffold, to the card at its left:
/// taps beside the card then reach the page.
class _CardArea extends RoundedRectangleBorder {
  const _CardArea();

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => Path()
    ..addRect(
      rect.topLeft &
          Size(FlipperMessageLayout._cardWidth(rect.width), rect.height),
    );
}

/// Sizes and places a SnackBar's card from the room there is now, so it
/// follows a window being resized and [FlipperMessageLayout.reservedHeight].
class _SnackBarCard extends StatelessWidget {
  const _SnackBarCard({
    required this.swipeKey,
    required this.onSwiped,
    required this.child,
  });

  /// How much higher a message sits on a computer than on a phone.
  static const double _computerRaise = 8;

  final Key swipeKey;
  final VoidCallback onSwiped;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final inside = constraints.maxWidth;
      return ValueListenableBuilder(
        valueListenable: FlipperMessageLayout.reservedHeight,
        builder: (_, taken, child) => Padding(
          padding: EdgeInsets.only(
            bottom: FlipperMessageLayout._isPhoneInside(inside)
                ? 0
                : _computerRaise + taken,
          ),
          child: child,
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          heightFactor: 1,
          child: SizedBox(
            width: FlipperMessageLayout._cardWidth(inside),
            // Not the SnackBar's own swipe: that one is measured against the
            // whole Scaffold, so a wide window would need a very long drag.
            child: Dismissible(
              key: swipeKey,
              resizeDuration: null,
              onDismissed: (_) => onSwiped(),
              child: child,
            ),
          ),
        ),
      );
    },
  );
}

class _Palette {
  const _Palette({
    required this.surface,
    required this.line,
    required this.title,
    required this.detail,
    required this.close,
    required this.success,
    required this.error,
    required this.warning,
    required this.info,
  });

  static const light = _Palette(
    surface: PosTokens.surface,
    line: PosTokens.line,
    title: PosTokens.ink1,
    detail: PosTokens.ink2,
    close: PosTokens.ink3,
    success: PosTokens.gainInk,
    error: PosTokens.lossInk,
    warning: PosTokens.warnInk,
    info: PosTokens.blue,
  );

  static const dark = _Palette(
    surface: Color(0xFF1A202C),
    line: Color(0xFF3A3F49),
    title: Color(0xFFF7F9FE),
    detail: Color(0xFFBBC3CD),
    close: Color(0xFF9AA5B8),
    success: Color(0xFF4ADE80),
    error: Color(0xFFFDA29B),
    warning: Color(0xFFFBBF24),
    info: Color(0xFF93B4FD),
  );

  static _Palette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  final Color surface;
  final Color line;
  final Color title;
  final Color detail;
  final Color close;
  final Color success;
  final Color error;
  final Color warning;
  final Color info;

  Color ink(FlipperMessageTone tone) => switch (tone) {
    FlipperMessageTone.success => success,
    FlipperMessageTone.error => error,
    FlipperMessageTone.warning => warning,
    FlipperMessageTone.info => info,
  };

  ShapeBorder get shape => RoundedRectangleBorder(
    borderRadius: const BorderRadius.all(Radius.circular(8)),
    side: BorderSide(color: line),
  );
}

IconData _iconOf(FlipperMessageTone tone) => switch (tone) {
  FlipperMessageTone.success => Icons.check_circle_rounded,
  FlipperMessageTone.error => Icons.error_outline_rounded,
  FlipperMessageTone.warning => Icons.warning_amber_rounded,
  FlipperMessageTone.info => Icons.info_outline_rounded,
};

/// Flipper's one message design: a white card with a coloured icon, a title,
/// and when needed a detail line and buttons.
///
/// Show it with [showFlipperMessage]. Use the widget itself only for a
/// message that lives in an overlay.
class FlipperMessageCard extends StatelessWidget {
  const FlipperMessageCard({
    super.key,
    required this.title,
    this.detail,
    this.error,
    this.tone = FlipperMessageTone.info,
    this.icon,
    this.busy = false,
    this.actions = const [],
    this.onClose,
    this.onTap,
  });

  final String title;
  final String? detail;

  /// What went wrong with one of the [actions], in red under [detail].
  final String? error;
  final FlipperMessageTone tone;

  /// Instead of the tone's own icon.
  final IconData? icon;

  /// Shows a spinner instead of the icon.
  final bool busy;
  final List<FlipperMessageAction> actions;

  /// No close button when null.
  final VoidCallback? onClose;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = _Palette.of(context);
    return _Surface(
      palette: palette,
      child: InkWell(
        onTap: onTap,
        child: Semantics(
          liveRegion: true,
          container: true,
          child: _Body(card: this, palette: palette),
        ),
      ),
    );
  }
}

class _Surface extends StatelessWidget {
  const _Surface({required this.palette, required this.child});

  final _Palette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: palette.surface,
    elevation: 8,
    shadowColor: Colors.black38,
    shape: palette.shape,
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _Body extends StatelessWidget {
  const _Body({required this.card, required this.palette});

  final FlipperMessageCard card;
  final _Palette palette;

  @override
  Widget build(BuildContext context) {
    final ink = palette.ink(card.tone);
    final isProblem =
        card.tone == FlipperMessageTone.error ||
        card.tone == FlipperMessageTone.warning;
    final onClose = card.onClose;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 6, onClose == null ? 14 : 4, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              children: [
                if (card.busy)
                  SizedBox.square(
                    dimension: 20,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ink,
                      ),
                    ),
                  )
                else
                  Icon(card.icon ?? _iconOf(card.tone), color: ink, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    card.title,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: isProblem ? ink : palette.title,
                    ),
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    // Null-safe: an overlay above MaterialApp has none.
                    tooltip: Localizations.of<MaterialLocalizations>(
                      context,
                      MaterialLocalizations,
                    )?.closeButtonTooltip,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    color: palette.close,
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
          ),
          for (final (text, color) in [
            (card.detail, palette.detail),
            (card.error, palette.error),
          ])
            if (text != null && text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(30, 0, 10, 6),
                child: Text(
                  text,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    height: 1.3,
                    color: color,
                  ),
                ),
              ),
          if (card.actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(30, 2, 10, 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in card.actions)
                    FlipperButton(
                      key: action.key,
                      text: action.label,
                      height: 40,
                      radius: 8,
                      color: switch (action.kind) {
                        FlipperMessageActionKind.primary => PosTokens.blue,
                        FlipperMessageActionKind.plain => palette.line,
                        FlipperMessageActionKind.danger => PosTokens.lossInk,
                      },
                      textColor: action.kind == FlipperMessageActionKind.plain
                          ? palette.title
                          : null,
                      width: action.kind == FlipperMessageActionKind.primary
                          ? 200
                          : 120,
                      onPressed: action.onPressed,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Places [child] where messages go, for one shown in an overlay instead of
/// by a Scaffold. Taps beside the card reach the page under it.
class FlipperMessagePosition extends StatelessWidget {
  const FlipperMessagePosition({super.key, required this.child});

  /// Clears a phone's bottom bar, which an overlay knows nothing about.
  static const double _phoneBottom = 80;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final phone = FlipperMessageLayout.isPhone(media.size.width);
    final inset = math.max(media.padding.bottom, media.viewInsets.bottom);
    return ValueListenableBuilder(
      valueListenable: FlipperMessageLayout.reservedHeight,
      builder: (context, taken, child) => Padding(
        padding: EdgeInsets.fromLTRB(
          FlipperMessageLayout.sideGap,
          media.padding.top + 8,
          FlipperMessageLayout.sideGap,
          inset + (phone ? _phoneBottom : 20 + taken),
        ),
        child: child,
      ),
      child: Align(
        alignment: phone ? Alignment.bottomCenter : Alignment.bottomLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: phone ? double.infinity : FlipperMessageLayout.maxWidth,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Shows [title] as Flipper's message card, in place of the one on screen.
///
/// Returns null when there is no Scaffold to show it in. After an `await`,
/// use a messenger taken before it: [FlipperMessenger.showFlipperMessage].
ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? showFlipperMessage(
  BuildContext context,
  String title, {
  String? detail,
  FlipperMessageTone tone = FlipperMessageTone.info,
  IconData? icon,
  bool busy = false,
  List<FlipperMessageAction> actions = const [],
  Duration duration = const Duration(seconds: 4),
  double lift = 0,
}) {
  final host = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
  return host?._show(
    title,
    from: context,
    detail: detail,
    tone: tone,
    icon: icon,
    busy: busy,
    actions: actions,
    duration: duration,
    lift: lift,
  );
}

extension FlipperMessenger on ScaffoldMessengerState {
  /// Shows [title] as Flipper's message card, in place of the one on screen.
  ///
  /// Pressing one of the [actions] closes the card first. [lift] raises it
  /// above a bar that the Scaffold does not know about.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? showFlipperMessage(
    String title, {
    Key? key,
    String? detail,
    FlipperMessageTone tone = FlipperMessageTone.info,
    IconData? icon,
    bool busy = false,
    List<FlipperMessageAction> actions = const [],
    Duration duration = const Duration(seconds: 4),
    double lift = 0,
  }) => _show(
    title,
    key: key,
    detail: detail,
    tone: tone,
    icon: icon,
    busy: busy,
    actions: actions,
    duration: duration,
    lift: lift,
  );

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _show(
    String title, {
    required String? detail,
    required FlipperMessageTone tone,
    required IconData? icon,
    required bool busy,
    required List<FlipperMessageAction> actions,
    required Duration duration,
    required double lift,
    BuildContext? from,
    Key? key,
  }) {
    if (!mounted) return null;
    final palette = _Palette.of(from ?? context);
    final card = FlipperMessageCard(
      title: title,
      detail: detail,
      tone: tone,
      icon: icon,
      busy: busy,
      onClose: hideCurrentSnackBar,
      actions: [
        for (final action in actions)
          FlipperMessageAction(
            key: action.key,
            label: action.label,
            kind: action.kind,
            onPressed: action.onPressed == null
                ? null
                : () {
                    hideCurrentSnackBar();
                    action.onPressed!();
                  },
          ),
      ],
    );
    // Not only the one on screen: others may still wait behind one that is
    // closing, and would show after this newer message.
    clearSnackBars();
    return showSnackBar(
      SnackBar(
        key: key,
        behavior: SnackBarBehavior.floating,
        // The card inside draws itself, so it can move while it shows.
        backgroundColor: Colors.transparent,
        elevation: 0,
        clipBehavior: Clip.none,
        shape: const _CardArea(),
        margin: EdgeInsets.fromLTRB(
          FlipperMessageLayout.sideGap,
          FlipperMessageLayout._shadowRoom,
          FlipperMessageLayout.sideGap,
          12 + lift,
        ),
        padding: EdgeInsets.zero,
        duration: duration,
        dismissDirection: DismissDirection.none,
        content: _SnackBarCard(
          swipeKey: UniqueKey(),
          onSwiped: () =>
              removeCurrentSnackBar(reason: SnackBarClosedReason.swipe),
          child: _Surface(
            palette: palette,
            child: _Body(card: card, palette: palette),
          ),
        ),
      ),
    );
  }
}
