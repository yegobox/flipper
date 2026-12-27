import 'package:flutter/material.dart';
import 'package:flipper_overlay/flipper_overlay.dart';

class FlipperDialogs {
  static showSuccessDialog(BuildContext context, String type, String message) {
    showSimpleNotification(
      message,
      tone: FlipperMessageTone.success,
    );
  }

  static showErrorDialog(BuildContext context, String type, String message) {
    showSimpleNotification(
      message,
      tone: FlipperMessageTone.error,
    );
  }
}
