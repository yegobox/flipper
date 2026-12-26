import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/constants.dart';

/// When and by whom a reviewed ticket was handed over, written on the sale's
/// Ditto row next to its status.
///
/// Not on [ITransaction], on purpose: a computer that saves its own copy of
/// the whole sale (the signing computer did so before Store version
/// 1.775, #1106) puts back
/// `awaitingHandover` and clears `handoverAt`, but leaves a field it does not
/// know. So this outlives the overwrite, and any till can complete the ticket
/// again.
///
/// `updateTransaction` writes them together with the status, so a completed
/// ticket never lacks them.
const String ticketHandedOverAtField = 'ticketHandedOverAt';
const String ticketHandedOverByField = 'ticketHandedOverBy';

/// Whether [row] was handed over, but an older copy says it still waits.
bool ticketHandoverWasUndone(Map<String, dynamic> row) =>
    row['status'] == AWAITING_HANDOVER &&
    (row[ticketHandedOverAtField]?.toString() ?? '').isNotEmpty;

/// The stored row of [transactionId], or null.
Future<Map<String, dynamic>?> ticketRowOnStore(
  dynamic store,
  String transactionId,
) async {
  final result = await store.execute(
    'SELECT * FROM transactions WHERE _id = :id OR id = :id LIMIT 1',
    arguments: {'id': transactionId},
  );
  if (result.items.isEmpty) return null;
  return Map<String, dynamic>.from(result.items.first.value as Map);
}

/// Completes a ticket again whose handover was undone
/// ([ticketHandoverWasUndone]). Writes only its status: it was signed, and its
/// stock was taken out, the first time.
Future<void> completeHandedOverTicketAgain(
  dynamic store,
  Map<String, dynamic> row,
) async => store.execute(
  'UPDATE transactions SET status = :complete, handoverAt = :at, '
  'handoverBy = :by, updatedAt = :now '
  'WHERE _id = :id AND status = :awaiting',
  arguments: {
    'id': row['_id'] ?? row['id'],
    'complete': COMPLETE,
    'awaiting': AWAITING_HANDOVER,
    'at': row[ticketHandedOverAtField],
    'by': row[ticketHandedOverByField],
    'now': DateTime.now().toIso8601String(),
  },
);

final Set<Object?> _completingAgain = {};

/// [completeHandedOverTicketAgain], tried again after each of [waits] when it
/// fails: the list hides the ticket, and may not hear of it again for long.
/// Never throws. Does nothing while the same ticket is being completed.
Future<void> repairHandedOverTicket(
  dynamic store,
  Map<String, dynamic> row, {
  List<Duration> waits = const [
    Duration(seconds: 1),
    Duration(seconds: 5),
    Duration(seconds: 30),
  ],
}) async {
  final id = row['_id'] ?? row['id'];
  if (!_completingAgain.add(id)) return;
  try {
    talker.warning('Ticket $id was handed over; completing it again');
    for (var i = 0; ; i++) {
      try {
        return await completeHandedOverTicketAgain(store, row);
      } catch (e, s) {
        talker.error('Handed-over ticket $id not completed again: $e', s);
        if (i == waits.length) return;
        await Future<void>.delayed(waits[i]);
      }
    }
  } finally {
    _completingAgain.remove(id);
  }
}
