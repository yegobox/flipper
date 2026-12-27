import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:flutter/material.dart';

class Toast {
  Toast._private();

  /// Show the view or text notification for a short period of time.
  /// This time could be user-definable.
  // ignore: constant_identifier_names
  static const LENGTH_SHORT = Duration(milliseconds: 2000);

  /// Show the view or text notification for a long period of time.
  /// This time could be user-definable.
  // ignore: constant_identifier_names
  static const LENGTH_LONG = Duration(milliseconds: 3500);
}

/// Shows [message] as Flipper's message card for a short while. A newer toast
/// takes its place.
///
/// [duration]: usually [Toast.LENGTH_SHORT] or [Toast.LENGTH_LONG].
void toast(
  String message, {
  Duration duration = Toast.LENGTH_SHORT,
  FlipperMessageTone tone = FlipperMessageTone.info,
  BuildContext? context,
}) {
  if (duration <= Duration.zero) {
    //fast fail
    return;
  }

  showSimpleNotification(
    message,
    tone: tone,
    key: const ValueKey('overlay_toast'),
    duration: duration,
    context: context,
  );
}
