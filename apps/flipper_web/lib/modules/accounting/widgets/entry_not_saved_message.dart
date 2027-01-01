import 'package:flipper_accounting/accounting_ledger_repository.dart'
    show EntryNotSyncedException;
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, showFlipperMessage;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_poster.dart';
import 'package:flutter/widgets.dart';

/// Says that the ledger did not take an entry, and why.
void showEntryNotCreated(BuildContext context, Object error) {
  final l10n = context.flipperL10n;
  showFlipperMessage(
    context,
    l10n.booksCouldNotCreateEntry,
    detail: _reason(l10n, error),
    tone: FlipperMessageTone.error,
  );
}

/// Says that the invoice or bill [number] was not deleted, and why.
void showDocNotDeleted(BuildContext context, String number, Object error) {
  final l10n = context.flipperL10n;
  showFlipperMessage(
    context,
    l10n.booksDocNotDeleted(number),
    detail: _reason(l10n, error),
    tone: FlipperMessageTone.error,
  );
}

String _reason(FlipperAppLocalizations l10n, Object error) => switch (error) {
  ClosedPeriodException() => l10n.booksMonthIsClosed(error.month),
  DocumentHasPaymentsException() => l10n.booksDocHasPayments,
  EntryNotSyncedException() => l10n.booksEntryNotSynced,
  _ => '$error',
};
