import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flipper_overlay/flipper_overlay.dart';

/// Popup a notification at the top of screen.
///
/// [duration] the notification display duration , overlay will auto dismiss after [duration].
/// if null , will be set to [kNotificationDuration].
/// if zero , will not auto dismiss in the future.
///
/// [position] the position of notification, default is [NotificationPosition.top],
/// can be [NotificationPosition.top] or [NotificationPosition.bottom].
///
OverlaySupportEntry showOverlayNotification(
  WidgetBuilder builder, {
  Duration? duration,
  Key? key,
  NotificationPosition position = NotificationPosition.top,
  BuildContext? context,
}) {
  duration ??= kNotificationDuration;
  return showOverlay(
    (context, t) {
      var alignment = MainAxisAlignment.start;
      if (position == NotificationPosition.bottom) {
        alignment = MainAxisAlignment.end;
      }
      return Column(
        mainAxisAlignment: alignment,
        children: <Widget>[
          position == NotificationPosition.top
              ? TopSlideNotification(builder: builder, progress: t)
              : BottomSlideNotification(builder: builder, progress: t),
        ],
      );
    },
    duration: duration,
    key: key,
    context: context,
  );
}

/// Shows [title] as Flipper's message card, above every screen.
///
/// Unlike `showFlipperMessage` it needs no Scaffold and no context. [duration]
/// defaults to [kNotificationDuration]; [autoDismiss] false keeps it until it
/// is closed.
OverlaySupportEntry showSimpleNotification(
  String title, {
  String? detail,
  FlipperMessageTone tone = FlipperMessageTone.info,
  IconData? icon,
  Duration? duration,
  Key? key,
  bool autoDismiss = true,
  VoidCallback? onTap,
  BuildContext? context,
}) {
  return showOverlay(
    (context, t) => Opacity(
      opacity: t,
      child: FlipperMessagePosition(
        child: FlipperMessageCard(
          title: title,
          detail: detail,
          tone: tone,
          icon: icon,
          onTap: onTap,
          onClose: () => OverlaySupportEntry.of(context)?.dismiss(),
        ),
      ),
    ),
    duration: autoDismiss ? duration : Duration.zero,
    key: key,
    context: context,
  );
}
