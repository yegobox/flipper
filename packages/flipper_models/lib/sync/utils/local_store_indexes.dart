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

/// One local index: where it lives, its name and the DQL that creates it.
typedef LocalStoreIndex = ({
  String collection,
  String field,
  String name,
  String statement,
});

/// Every index [kLocalStoreIndexedFields] asks for, in order.
///
/// The single place the naming rule lives: the statements, the existence check
/// and the tests all read these records, so a name and its statement can never
/// drift apart.
List<LocalStoreIndex> localStoreIndexes() => [
  for (final entry in kLocalStoreIndexedFields.entries)
    for (final field in entry.value)
      (
        collection: entry.key,
        field: field,
        name: 'idx_${entry.key}_$field',
        statement:
            'CREATE INDEX IF NOT EXISTS idx_${entry.key}_$field '
            'ON ${entry.key} ($field)',
      ),
];

/// `CREATE INDEX IF NOT EXISTS` statements for [kLocalStoreIndexedFields].
List<String> localStoreIndexStatements() => [
  for (final index in localStoreIndexes()) index.statement,
];

const _nameKeys = ['name', 'index_name', 'indexName'];
const _collectionKeys = ['collection', 'collection_name', 'collectionName'];

String? _firstString(Map<dynamic, dynamic> row, List<String> keys) {
  for (final key in keys) {
    final value = row[key];
    if (value is String && value.isNotEmpty) return value;
  }
  return null;
}

/// What the store says it holds, read from `system:indexes`.
///
/// Ditto does not document the row shape, so a row is matched by every form
/// it plausibly takes: `name` + `collection` fields, an `_id` of
/// `collection.name`, a bare `_id` of `name`, or an `_id` that is itself a map
/// of those fields.
class _HeldIndexes {
  _HeldIndexes(this.rows) {
    for (final row in rows) {
      _add(row);
      final id = row['_id'];
      if (id is Map) {
        _add(id);
      } else if (id is String && id.isNotEmpty) {
        final collection = _firstString(row, _collectionKeys);
        if (id.contains('.')) {
          _qualified.add(id);
        } else if (collection != null) {
          _qualified.add('$collection.$id');
        } else {
          _bare.add(id);
        }
      }
    }
  }

  final List<Map<dynamic, dynamic>> rows;
  final Set<String> _qualified = {};
  final Set<String> _bare = {};

  void _add(Map<dynamic, dynamic> row) {
    final name = _firstString(row, _nameKeys);
    if (name == null) return;
    final collection = _firstString(row, _collectionKeys);
    if (collection != null) {
      _qualified.add('$collection.$name');
    } else {
      _bare.add(name);
    }
  }

  /// True only when a row positively names [index].
  bool holds(LocalStoreIndex index) =>
      _qualified.contains('${index.collection}.${index.name}') ||
      _bare.contains(index.name);

  /// The identifying fields of the first [cap] rows, for the log.
  String describe({int cap = 30}) {
    final shown = [
      for (final row in rows.take(cap))
        {
          for (final key in ['_id', ..._nameKeys, ..._collectionKeys])
            if (row.containsKey(key)) key: row[key],
        },
    ];
    final more = rows.length > cap ? ' (+${rows.length - cap} more)' : '';
    return '$shown$more';
  }
}

/// The indexes the store holds, or null when `system:indexes` cannot be read.
Future<_HeldIndexes?> _readHeldIndexes(dynamic ditto) async {
  try {
    final result = await ditto.store.execute('SELECT * FROM system:indexes');
    return _HeldIndexes([
      for (final doc in result.items) Map<dynamic, dynamic>.from(doc.value),
    ]);
  } catch (e) {
    talker.warning(
      '[local_store_index] cannot read system:indexes, creating all — $e',
    );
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
/// An index is skipped only when a `system:indexes` row positively names it.
/// If that read fails, or returns rows of which none names any expected index
/// (an id format this code does not know), every index is created, as before
/// the existence check, and the rows are logged once so the format can be read
/// off a device.
///
/// Best-effort per statement: an index that cannot be created is a slow query,
/// not a broken app, so a failure is logged and the rest still run.
///
/// The guard is per process, not per store. It is set only after a pass in
/// which every missing index was created; a pass with a failure, or one that
/// threw, leaves it unset so the next caller (the next store open, or the
/// first cart write's scan probe) tries again. A retry runs only the
/// statements that failed: every index created or confirmed present is
/// remembered for the process, so the first sale never waits behind a full
/// pass of creates again. Concurrent callers share the pass in flight. Never
/// throws.
Future<void> ensureLocalStoreIndexes({required dynamic ditto}) {
  if (ditto == null || _ensured) return Future<void>.value();
  return _inFlight ??= _ensureOnce(ditto)
      .then((ok) {
        if (ok) _ensured = true;
      })
      .whenComplete(() => _inFlight = null);
}

/// One pass; true when nothing failed.
Future<bool> _ensureOnce(dynamic ditto) async {
  try {
    final sw = Stopwatch()..start();
    final indexes = localStoreIndexes();
    var held = await _readHeldIndexes(ditto);
    if (held != null && held.rows.isNotEmpty && !indexes.any(held.holds)) {
      if (!_loggedUnknownFormat) {
        _loggedUnknownFormat = true;
        talker.warning(
          '[local_store_index] system:indexes has ${held.rows.length} row(s) '
          'but none match an expected index; skipping the fast path and '
          'creating all. Rows: ${held.describe()}',
        );
      }
      held = null;
    }
    var created = 0;
    var skipped = 0;
    var failed = 0;
    for (final index in indexes) {
      if (_present.contains(index.name) ||
          (held != null && held.holds(index))) {
        _present.add(index.name);
        skipped++;
        continue;
      }
      // Let frames and observers run between two index builds.
      await Future<void>.delayed(Duration.zero);
      if (await _create(ditto, index.statement)) {
        _present.add(index.name);
        created++;
      } else {
        failed++;
      }
    }
    talker.warning(
      '[local_store_index] created $created, already present $skipped, '
      '$failed failed, in ${sw.elapsedMilliseconds}ms',
    );
    if (created > 0 || failed > 0) await logLocalStoreIndexes(ditto: ditto);
    return failed == 0;
  } catch (e) {
    talker.warning('[local_store_index] pass failed, will retry — $e');
    return false;
  }
}

/// Whether [error] says the index is already there, which is what was wanted.
bool _alreadyExists(Object error) =>
    '$error'.toLowerCase().contains('already exists');

/// Runs one create statement; false when the index is still missing after it.
///
/// An "already exists" error counts as success: on an SDK without
/// `IF NOT EXISTS`, the plain form fails that way for every index already
/// built, and counting it as a failure would retry all of them.
Future<bool> _create(dynamic ditto, String statement) async {
  try {
    await ditto.store.execute(statement);
    return true;
  } catch (e) {
    if (_alreadyExists(e)) return true;
    // `IF NOT EXISTS` may not be accepted by every SDK version; a rejected
    // statement leaves the field unindexed and the failure silent, so try
    // the plain form before giving up on it.
    final plain = statement.replaceFirst(
      'CREATE INDEX IF NOT EXISTS ',
      'CREATE INDEX ',
    );
    try {
      await ditto.store.execute(plain);
      return true;
    } catch (e2) {
      if (_alreadyExists(e2)) return true;
      talker.warning('[local_store_index] failed: $plain — $e2');
      return false;
    }
  }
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
Future<void>? _inFlight;
bool _loggedUnknownFormat = false;

/// Names of the indexes this process created or saw in `system:indexes`.
final Set<String> _present = {};

/// Clears the per-process guard, the once-only log flag and the set of
/// indexes known to exist, for tests.
void resetLocalStoreIndexesForTest() {
  _ensured = false;
  _inFlight = null;
  _loggedUnknownFormat = false;
  _present.clear();
}
