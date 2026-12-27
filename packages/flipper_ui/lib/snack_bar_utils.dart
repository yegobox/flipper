import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Enum for different notification types
enum NotificationType {
  success,
  error,
  warning,
  info,
}

FlipperMessageTone _toneOf(NotificationType type) => switch (type) {
      NotificationType.success => FlipperMessageTone.success,
      NotificationType.error => FlipperMessageTone.error,
      NotificationType.warning => FlipperMessageTone.warning,
      NotificationType.info => FlipperMessageTone.info,
    };

/// Shows [message] as Flipper's message card ([showFlipperMessage]) with a
/// light vibration on phones.
///
/// [actionLabel] and [onAction] together add one button.
void showCustomSnackBarUtil(
  BuildContext context,
  String message, {
  NotificationType type = NotificationType.success,
  Duration duration = const Duration(seconds: 4),
  IconData? icon,
  VoidCallback? onAction,
  String? actionLabel,
  bool enableHapticFeedback = true,
}) {
  if (!context.mounted) return;

  if (enableHapticFeedback) {
    _triggerHapticFeedback(type);
  }
  showFlipperMessage(
    context,
    message,
    tone: _toneOf(type),
    icon: icon,
    duration: duration,
    actions: [
      if (actionLabel != null && onAction != null)
        FlipperMessageAction(label: actionLabel, onPressed: onAction),
    ],
  );
}

/// Asks before deleting [items], naming the first three.
void showDeletionConfirmationSnackBar<T>(
  BuildContext context,
  List<T> items,
  String Function(T) getDisplayName,
  Future<void> Function() onConfirm, {
  bool enableHapticFeedback = true,
  String? customTitle,
  String? customWarning,
}) {
  if (!context.mounted) return;

  if (enableHapticFeedback) {
    HapticFeedback.mediumImpact();
  }
  final l10n = context.flipperL10n;
  showFlipperMessage(
    context,
    customTitle ?? l10n.uiDeleteItemsQuestion(items.length),
    detail: [
      for (final item in items.take(3)) '• ${getDisplayName(item)}',
      if (items.length > 3) l10n.uiMoreItems(items.length - 3),
      customWarning ?? l10n.actionCannotBeUndone,
    ].join('\n'),
    tone: FlipperMessageTone.error,
    icon: Icons.delete_outline_rounded,
    duration: const Duration(seconds: 6),
    actions: [
      FlipperMessageAction(
        label: l10n.cancel,
        kind: FlipperMessageActionKind.plain,
        onPressed: enableHapticFeedback ? HapticFeedback.lightImpact : () {},
      ),
      FlipperMessageAction(
        label: l10n.delete,
        kind: FlipperMessageActionKind.danger,
        onPressed: () {
          if (enableHapticFeedback) HapticFeedback.mediumImpact();
          onConfirm();
        },
      ),
    ],
  );
}

/// Shows a success notification
void showSuccessNotification(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 3),
  bool enableHapticFeedback = true,
}) {
  showCustomSnackBarUtil(
    context,
    message,
    type: NotificationType.success,
    duration: duration,
    enableHapticFeedback: enableHapticFeedback,
  );
}

/// Shows an error notification, optionally with an inline action button.
///
/// Pass [actionLabel] + [onAction] to embed a button (e.g. "Resend OTP")
/// directly in the snackbar instead of using a raw [ScaffoldMessenger] call.
void showErrorNotification(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 4),
  bool enableHapticFeedback = true,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  showCustomSnackBarUtil(
    context,
    message,
    type: NotificationType.error,
    duration: duration,
    enableHapticFeedback: enableHapticFeedback,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// Shows a warning notification
void showWarningNotification(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 4),
  bool enableHapticFeedback = true,
}) {
  showCustomSnackBarUtil(
    context,
    message,
    type: NotificationType.warning,
    duration: duration,
    enableHapticFeedback: enableHapticFeedback,
  );
}

/// Shows an info notification
void showInfoNotification(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 3),
  bool enableHapticFeedback = true,
}) {
  showCustomSnackBarUtil(
    context,
    message,
    type: NotificationType.info,
    duration: duration,
    enableHapticFeedback: enableHapticFeedback,
  );
}

/// Triggers haptic feedback based on notification type
void _triggerHapticFeedback(NotificationType type) {
  switch (type) {
    case NotificationType.success:
      HapticFeedback.lightImpact();
      break;
    case NotificationType.error:
      HapticFeedback.mediumImpact();
      break;
    case NotificationType.warning:
      HapticFeedback.lightImpact();
      break;
    case NotificationType.info:
      HapticFeedback.selectionClick();
      break;
  }
}
