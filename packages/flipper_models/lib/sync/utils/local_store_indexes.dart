import 'package:flipper_models/helperModels/talker.dart';

/// Local DQL indexes for the fields the app filters on constantly.
///
/// Ditto indexes every document's `_id` and nothing else by default, so a
/// `WHERE transactionId = …` walks the whole collection. Measured on a real
/// till before these existed: ~0.2ms a document, 5,789 line items and 9,984
/// transactions, so a single cart write spent 5.1s in three scans and 15ms on
/// the actual insert.
///
/// Indexes are created by executing DQL (there is no index method on the SDK
/// object, which is why grepping for an API found nothing), are local to the
/// device, are not replicated, and persist across restarts. Available from SDK
/// 4.12.0; the project is on 5.0.3.
///
/// Single-field only: composite indexes need SDK 5.1.0. From 4.13.0 a query
/// can combine several single-field indexes through union/intersect scans, so
/// `WHERE transactionId = :t AND variantId = :v` uses both of the indexes
/// below rather than needing one composite index over the pair.
const Map<String, List<String>> kLocalStoreIndexedFields = {
  // The cart hot path: every tap looks a line up by transaction and variant.
  'transaction_items': ['transactionId', 'variantId', 'branchId'],
  // Cart, tickets, reports and every branch-wide observer filter these.
  // Books filters `branchId = :b OR branch_id = :b`, and an OR only uses
  // indexes when every side of it has one.
  'transactions': ['branchId', 'branch_id', 'status', 'createdAt'],
  // Resolved per tap before a line is written.
  'variants': ['productId', 'branchId'],
  'stocks': ['variantId', 'branchId'],
  // Books reads a business's ledger with `businessId = :b OR business_id = :b`
  // (an OR needs both fields indexed) and heals lines by entry id. Every bill,
  // invoice, payment and recurring post first looks its entry up by
  // `transactionId`.
  'journal_entries': ['businessId', 'business_id', 'transactionId'],
  'journal_lines': ['businessId', 'business_id', 'journalEntryId'],
  // The rest of Books, all read per business while a form is open.
  'chart_of_accounts': ['businessId', 'business_id'],
  'accounting_documents': ['businessId'],
  'accounting_contacts': ['businessId'],
  'bank_statement_lines': ['businessId'],
  'accounting_settings': ['businessId'],
  'accounting_audit_logs': ['businessId'],
  'accounting_recurring_schedules': ['businessId'],
};

/// `CREATE INDEX IF NOT EXISTS` statements for [kLocalStoreIndexedFields].
List<String> localStoreIndexStatements() {
  return [
    for (final entry in kLocalStoreIndexedFields.entries)
      for (final field in entry.value)
        'CREATE INDEX IF NOT EXISTS idx_${entry.key}_$field '
            'ON ${entry.key} ($field)',
  ];
}

/// Collection and name of every index [localStoreIndexStatements] creates, as
/// the `_id` Ditto reports for it in `system:indexes` (`collection.name`).
Set<String> expectedLocalStoreIndexIds() => {
  for (final entry in kLocalStoreIndexedFields.entries)
    for (final field in entry.value) '${entry.key}.idx_${entry.key}_$field',
};

/// The `_id`s of the indexes the store holds, or null when it cannot be read.
Future<Set<String>?> _existingIndexIds(dynamic ditto) async {
  try {
    final result = await ditto.store.execute('SELECT * FROM system:indexes');
    return {
      for (final doc in result.items)
        '${Map<String, dynamic>.from(doc.value)['_id']}',
    };
  } catch (_) {
    return null;
  }
}

/// Creates the local indexes that are missing, once, off the hot path.
///
/// `CREATE INDEX IF NOT EXISTS` still takes the store's write lock, and 25 of
/// them back to back held it for 5s on a launch where every index already
/// existed (9s on the first), blocking observer opens by up to 3s. So the
/// store is asked what it holds first and only the missing ones are created,
/// yielding to the event loop between statements. A steady-state launch is one
/// read.
///
/// Best-effort per statement: an index that cannot be created is a slow query,
/// not a broken app, so a failure is logged and the rest still run.
Future<void> ensureLocalStoreIndexes({required dynamic ditto}) async {
  if (ditto == null) return;
  if (_ensured) return;
  _ensured = true;

  final sw = Stopwatch()..start();
  final existing = await _existingIndexIds(ditto);
  final statements = localStoreIndexStatements();
  final expected = expectedLocalStoreIndexIds().toList();
  var created = 0;
  var skipped = 0;
  var failed = 0;
  for (var i = 0; i < statements.length; i++) {
    if (existing != null && existing.contains(expected[i])) {
      skipped++;
      continue;
    }
    // Let frames and observers run between two index builds.
    await Future<void>.delayed(Duration.zero);
    final statement = statements[i];
    try {
      await ditto.store.execute(statement);
      created++;
    } catch (e) {
      // `IF NOT EXISTS` may not be accepted by every SDK version; a rejected
      // statement leaves the field unindexed and the failure silent, so try
      // the plain form before giving up on it.
      final plain = statement.replaceFirst(
        'CREATE INDEX IF NOT EXISTS ',
        'CREATE INDEX ',
      );
      try {
        await ditto.store.execute(plain);
        created++;
      } catch (e2) {
        failed++;
        talker.warning('[local_store_index] failed: $plain — $e2');
      }
    }
  }
  talker.warning(
    '[local_store_index] created $created, already present $skipped, '
    '$failed failed, in ${sw.elapsedMilliseconds}ms',
  );
  if (created > 0 || failed > 0) await logLocalStoreIndexes(ditto: ditto);
}

/// Logs the indexes the store actually holds.
///
/// The only way to tell "the index was created" from "the query ignored it".
Future<void> logLocalStoreIndexes({required dynamic ditto}) async {
  if (ditto == null) return;
  try {
    final result = await ditto.store.execute('SELECT * FROM system:indexes');
    final described = result.items
        .map((doc) => Map<String, dynamic>.from(doc.value).toString())
        .join(' | ');
    talker.warning(
      '[local_store_index] store holds ${result.items.length}: $described',
    );
  } catch (e) {
    talker.warning('[local_store_index] cannot list system:indexes — $e');
  }
}

bool _ensured = false;

/// Lets a re-login rebuild indexes against a freshly opened store.
void resetLocalStoreIndexesForTest() => _ensured = false;
