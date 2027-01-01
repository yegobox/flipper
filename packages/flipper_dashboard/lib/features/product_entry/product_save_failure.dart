import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_services/GlobalLogError.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/widgets.dart';

/// What a product save that failed tells the user.
///
/// RRA not answering is not a failure (the product is saved and Flipper sends
/// it by itself), so a screen that still gets one says just that.
String productSaveErrorMessage(FlipperAppLocalizations l10n, Object error) {
  if (error is RraNotAnsweringException) return l10n.dpaSavedRraNotAnswering;
  final raw = error.toString().replaceFirst('Exception: ', '');
  final lower = raw.toLowerCase();
  if (lower.contains('timeout') || lower.contains('connection')) {
    return l10n.dpaRraTimeout;
  }
  if (lower.contains('saveitems') ||
      lower.contains('savestockitems') ||
      lower.contains('savestockmaster') ||
      lower.contains('rra ')) {
    return l10n.dpaRraReportingFailed(raw);
  }
  return l10n.dpaSaveProductFailed(raw);
}

/// Reports a failed product save: the error itself, with its stack.
/// The log adds the business on its own.
void reportProductSaveFailure(Object error, StackTrace stackTrace) {
  unawaited(
    GlobalErrorHandler.logError(
      error,
      stackTrace: stackTrace,
      type: 'PRODUCT-CREATION',
      context: {'timestamp': DateTime.now().toIso8601String()},
    ),
  );
}

/// After a product save: an amber "Saved. RRA is not answering…" when RRA
/// gave no answer, else [savedText] as a success. A null [savedText] means the
/// next screen already confirms the save (the phone's saved screen).
void showProductSavedNotice(
  BuildContext context, {
  required bool rraPending,
  String? savedText,
}) {
  if (rraPending) {
    showWarningNotification(
      context,
      context.flipperL10n.dpaSavedRraNotAnswering,
      duration: const Duration(seconds: 8),
    );
  } else if (savedText != null) {
    showSuccessNotification(context, savedText);
  }
}
