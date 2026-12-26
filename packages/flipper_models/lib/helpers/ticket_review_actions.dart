import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/ticket_handover_mark.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';

/// Ticket Review + Handover workflow (opt-in per business via
/// `Setting.enableTicketReviewWorkflow`).
///
/// [markTicketReviewed] / [recordTicketHandover] are status + audit-metadata
/// writes. When the workflow is on, `finalizeTicketHandover` signs *before*
/// [recordTicketHandover], and takes out stock and prints after it.
///
/// Each status call is guarded by [TransactionInterface.updateTransaction]'s
/// `requireCurrentStatus`, so a stale/duplicate tap (two reviewers, or a
/// reviewer and a stock manager racing) is a safe no-op rather than an
/// incorrect double transition.

/// Review-queue and post-review tickets are fully paid and audit-locked — they
/// must not be deleted from the Tickets list.
bool isTicketDeleteBlockedByReviewWorkflow(String? status) {
  final s = status ?? '';
  return s == PENDING_REVIEW || s == AWAITING_HANDOVER;
}

/// User-facing reason when [isTicketDeleteBlockedByReviewWorkflow] applies.
String ticketDeleteBlockedByReviewMessage(String? status) {
  if ((status ?? '') == AWAITING_HANDOVER) {
    return 'This ticket has been reviewed and cannot be deleted.';
  }
  return 'This ticket is paid and pending review — it cannot be deleted.';
}

/// Reviewer confirms the declared payment landed in the right channel.
/// Transitions `pendingReview` -> `awaitingHandover`.
Future<void> markTicketReviewed({
  required String transactionId,
  required String reviewedByUserId,
}) async {
  await ProxyService.getStrategy(Strategy.capella).updateTransaction(
    transactionId: transactionId,
    status: AWAITING_HANDOVER,
    reviewedBy: reviewedByUserId,
    reviewedAt: DateTime.now().toUtc(),
    requireCurrentStatus: PENDING_REVIEW,
  );
}

/// The ticket could not be marked completed. Its receipt may be signed
/// already, so this must never read as "recorded".
class TicketHandoverNotRecordedException implements Exception {
  const TicketHandoverNotRecordedException(this.transactionId, this.status);

  final String transactionId;

  /// What the ticket's row says, or null when there is none.
  final String? status;

  @override
  String toString() =>
      'Ticket $transactionId was not marked completed (status: $status).';
}

/// Statuses a ticket can move to while its receipt is being signed: another
/// till opened it in a cart, or sent it for review again. Its receipt exists
/// by now, so it is completed all the same.
const _completableAtHandover = {AWAITING_HANDOVER, PENDING_REVIEW, PENDING};

/// Stock manager confirms the item physically left stock. Transitions
/// `awaitingHandover` -> `completed` — the same terminal status/behavior as
/// today's normal sale completion (ticket disappears from the Tickets list).
///
/// Reads the ticket back, and throws [TicketHandoverNotRecordedException] when
/// it is not completed: the write is conditional on the status, so it can
/// change nothing without failing.
///
/// [store] is the Ditto store (default: the app's).
Future<void> recordTicketHandover({
  required String transactionId,
  required String handoverByUserId,
  dynamic store,
}) async {
  final dynamic db = store ?? DittoService.instance.dittoInstance?.store;
  if (db == null) {
    throw TicketHandoverNotRecordedException(transactionId, null);
  }
  final at = DateTime.now().toUtc();
  String? status;
  // Again when another till moves the ticket between the read and the write.
  for (var attempt = 0; attempt < 3; attempt++) {
    status = (await ticketRowOnStore(db, transactionId))?['status'] as String?;
    if (!_completableAtHandover.contains(status)) break;
    await ProxyService.getStrategy(Strategy.capella).updateTransaction(
      transactionId: transactionId,
      status: COMPLETE,
      handoverBy: handoverByUserId,
      handoverAt: at,
      requireCurrentStatus: status,
    );
  }
  if (status != COMPLETE) {
    status = (await ticketRowOnStore(db, transactionId))?['status'] as String?;
  }
  if (status != COMPLETE) {
    throw TicketHandoverNotRecordedException(transactionId, status);
  }
  try {
    await markTicketHandedOver(
      db,
      transactionId: transactionId,
      at: at.toIso8601String(),
      by: handoverByUserId,
    );
  } catch (e, s) {
    // It is completed; the mark only guards against an older copy.
    talker.warning('Handover mark not saved for $transactionId: $e', s);
  }
}
