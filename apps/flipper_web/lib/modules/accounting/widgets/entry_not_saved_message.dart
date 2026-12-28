import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, showFlipperMessage;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/widgets.dart';

/// Says that the ledger did not take an entry, and why.
void showEntryNotCreated(BuildContext context, Object error) {
  final l10n = context.flipperL10n;
  showFlipperMessage(
    context,
    l10n.booksCouldNotCreateEntry,
    detail: error is ClosedPeriodException
        ? l10n.booksMonthIsClosed(error.month)
        : '$error',
    tone: FlipperMessageTone.error,
  );
}
