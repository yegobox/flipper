import 'package:flipper_dashboard/customappbar.dart' show AppBarRoundIconButton;
import 'package:flipper_dashboard/theme/mpos_motion.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_press_button.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flutter/material.dart';

/// Building blocks shared by the phone transfer screens (driver deliveries,
/// handover, receive). They follow the mobile POS handoff: [MposTokens]
/// radii and blue gradient action, [MposMotion] timings, one primary action
/// per screen pinned to the bottom.

/// Tabular figures for counts and codes.
const List<FontFeature> kTabular = [FontFeature.tabularFigures()];

/// White top bar: round back button, title and a one-line subtitle.
class HandoverTopBar extends StatelessWidget implements PreferredSizeWidget {
  const HandoverTopBar({
    super.key,
    required this.title,
    this.subtitle,
    this.onBack,
    this.backIcon = Icons.arrow_back,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final IconData backIcon;
  final Widget? trailing;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: MposTokens.head,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 64,
          child: Row(
            children: [
              const SizedBox(width: 10),
              AppBarRoundIconButton(
                icon: backIcon,
                onPressed: onBack ?? () => Navigator.of(context).maybePop(),
                borderColor: PosTokens.line,
                iconColor: PosTokens.ink1,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: PosTokens.ink1,
                        letterSpacing: -0.2,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: PosTokens.ink3,
                        ),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[trailing!, const SizedBox(width: 12)],
              if (trailing == null) const SizedBox(width: 16),
            ],
          ),
        ),
      ),
    );
  }
}

/// The screen's one primary action: 56 px, blue gradient, white label.
class HandoverPrimaryButton extends StatelessWidget {
  const HandoverPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    return MposPressButton(
      onPressed: enabled ? onPressed : null,
      pressScale: 0.985,
      semanticLabel: label,
      child: AnimatedOpacity(
        duration: MposMotion.pressMedium,
        opacity: enabled || busy ? 1 : 0.4,
        child: Container(
          height: MposTokens.checkoutPrimaryHeight,
          width: double.infinity,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            gradient: enabled || busy ? MposTokens.gradBtn : null,
            color: enabled || busy ? null : PosTokens.ink4,
            boxShadow: enabled ? MposTokens.shadowBlue : null,
          ),
          alignment: Alignment.center,
          child: busy
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 19, color: Colors.white),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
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

/// A quieter companion to [HandoverPrimaryButton]: 52 px, outlined.
class HandoverSecondaryButton extends StatelessWidget {
  const HandoverSecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return MposPressButton(
      onPressed: onPressed,
      pressScale: 0.985,
      semanticLabel: label,
      child: Container(
        height: 52,
        width: double.infinity,
        decoration: BoxDecoration(
          color: PosTokens.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: PosTokens.lineStrong, width: 1.5),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: PosTokens.ink2),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: PosTokens.ink1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// White bar pinned to the bottom, above the home indicator.
class HandoverFooter extends StatelessWidget {
  const HandoverFooter({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: PosTokens.surface,
        border: Border(top: BorderSide(color: PosTokens.line)),
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Green check that pops in once (elastic), or appears at once with reduced
/// motion. Green only ever means "done".
class HandoverCheckBadge extends StatefulWidget {
  const HandoverCheckBadge({super.key, this.size = 84});

  final double size;

  @override
  State<HandoverCheckBadge> createState() => _HandoverCheckBadgeState();
}

class _HandoverCheckBadgeState extends State<HandoverCheckBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: MposMotion.checkPop,
  );
  late final Animation<double> _scale = CurvedAnimation(
    parent: _controller,
    curve: MposMotion.overshoot,
  );
  late final Animation<double> _tick = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.25, 1, curve: Curves.easeOutBack),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MposMotion.reducedMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          // A soft ring that leaves the badge as it lands. Laid out at the
          // badge's size (the Stack clamps it there) and grown when painted,
          // which layout cannot clamp.
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = Curves.easeOutCubic.transform(_controller.value);
              if (t >= 1) return const SizedBox.shrink();
              return IgnorePointer(
                child: Transform.scale(
                  scale: 1 + 0.7 * t,
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: MposTokens.gain.withValues(
                          alpha: 0.35 * (1 - t),
                        ),
                        width: 2,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          ScaleTransition(
            scale: _scale,
            child: Container(
              width: size,
              height: size,
              decoration: const BoxDecoration(
                color: MposTokens.gainTint,
                shape: BoxShape.circle,
              ),
              child: ScaleTransition(
                // The tick lands a beat after the disc.
                scale: _tick,
                child: Icon(
                  Icons.check_rounded,
                  size: size * 0.52,
                  color: MposTokens.gain,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Initials in a soft brand-tinted circle.
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({super.key, required this.initials, this.size = 40});

  final String initials;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: PosTokens.blueTint,
        shape: BoxShape.circle,
      ),
      child: Text(
        initials,
        style: TextStyle(
          fontSize: size * 0.36,
          fontWeight: FontWeight.w800,
          color: PosTokens.blue,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// Small pill for where a delivery is.
class DeliveryStagePill extends StatelessWidget {
  const DeliveryStagePill({super.key, required this.stage});

  final DeliveryStage stage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final (bg, fg, label) = switch (stage) {
      DeliveryStage.readyToPickUp => (
        MposTokens.pendTint,
        MposTokens.pend,
        l10n.deliveryStageReady,
      ),
      DeliveryStage.onTheWay => (
        PosTokens.blueTint,
        PosTokens.blue,
        l10n.deliveryStageOnTheWay,
      ),
      DeliveryStage.delivered => (
        MposTokens.gainTint,
        MposTokens.gainInk,
        l10n.deliveryStageDelivered,
      ),
    };
    // A delivery moving on (ready → on the way → delivered) eases into its
    // new colour and width instead of snapping.
    final duration = MposMotion.reducedMotion(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    return AnimatedContainer(
      duration: duration,
      curve: MposMotion.decelerate,
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: AnimatedSize(
        duration: duration,
        curve: MposMotion.decelerate,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: duration,
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            AnimatedDefaultTextStyle(
              duration: duration,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.04 * 11.5,
                color: fg,
              ),
              child: Text(label.toUpperCase()),
            ),
          ],
        ),
      ),
    );
  }
}
