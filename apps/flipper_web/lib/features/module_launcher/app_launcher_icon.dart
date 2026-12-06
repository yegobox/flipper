import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The one "All apps" glyph (3x3 dots). The POS side menu, the POS top bar and
/// Books all draw their launcher button from this, so it cannot drift again.
const String kAppLauncherSvg =
    '''<svg viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg">
  <circle cx="5" cy="5" r="1.5" fill="currentColor"/>
  <circle cx="12" cy="5" r="1.5" fill="currentColor"/>
  <circle cx="19" cy="5" r="1.5" fill="currentColor"/>
  <circle cx="5" cy="12" r="1.5" fill="currentColor"/>
  <circle cx="12" cy="12" r="1.5" fill="currentColor"/>
  <circle cx="19" cy="12" r="1.5" fill="currentColor"/>
  <circle cx="5" cy="19" r="1.5" fill="currentColor"/>
  <circle cx="12" cy="19" r="1.5" fill="currentColor"/>
  <circle cx="19" cy="19" r="1.5" fill="currentColor"/>
</svg>''';

class AppLauncherIcon extends StatelessWidget {
  const AppLauncherIcon({super.key, required this.color, this.size = 20});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SvgPicture.string(
      kAppLauncherSvg,
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
    );
  }
}
