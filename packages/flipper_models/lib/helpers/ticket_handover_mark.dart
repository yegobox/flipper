import 'package:flipper_services/constants.dart';

/// When and by whom a reviewed ticket was handed over, written on the sale's
/// Ditto row next to its status.
///
/// Not on [ITransaction], on purpose: a computer that saves its own copy of
/// the whole sale (the signing computer did so before 1.775) puts back
/// `awaitingHandover` and clears `handoverAt`, but leaves a field it does not
/// know. So this outlives the overwrite, and any till can complete the ticket
/// again.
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

/// Marks a completed ticket as handed over; the first mark stays.
Future<void> markTicketHandedOver(
  dynamic store, {
  required String transactionId,
  required String at,
  required String by,
}) async => store.execute(
  'UPDATE transactions SET $ticketHandedOverAtField = :at, '
  '$ticketHandedOverByField = :by '
  'WHERE (_id = :id OR id = :id) AND ($ticketHandedOverAtField IS NULL '
  'OR $ticketHandedOverAtField IS MISSING)',
  arguments: {'id': transactionId, 'at': at, 'by': by},
);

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
