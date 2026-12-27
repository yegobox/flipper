import 'package:flutter/material.dart';
import 'package:flipper_ui/snack_bar_utils.dart';

mixin SnackBarMixin {
  void showCustomSnackBar(
    BuildContext context,
    String message, {
    NotificationType type = NotificationType.success,
  }) {
    showCustomSnackBarUtil(context, message, type: type);
  }
}
