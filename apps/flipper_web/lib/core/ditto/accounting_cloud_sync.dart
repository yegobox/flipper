import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_web/core/utils/ditto_singleton.dart';
import 'package:flutter/foundation.dart';

final Set<String> _accountingSubscriptionKeys = {};

/// Bumped by [resetAccountingCloudSubscriptionKeys]. A registration loop
/// that started under an older generation stops: its business or branch is
/// no longer the one open.
var _accountingSubscriptionGeneration = 0;

/// Clears dedupe cache so the next bootstrap re-registers cloud subscriptions.
void resetAccountingCloudSubscriptionKeys() {
  _accountingSubscriptionKeys.clear();
  _accountingSubscriptionGeneration++;
  debugPrint('[Accounting] cloud subscription keys cleared');
}

/// The journal_lines subscriptions in force, all for one business (a manual
/// refresh registers the same query again). A business switch cancels them,
/// so the previous business's lines stop syncing.
({String key, List<dynamic> subscriptions})? _journalLinesSubscription;

/// Pause after each registration. `registerSubscription` is a synchronous
/// UI-thread call that can block while Ditto ingests, so thirteen of them
/// back to back froze Windows on a first Books visit; yielding between them
/// lets frames and input through.
@visibleForTesting
Duration accountingSubscriptionPace = const Duration(milliseconds: 40);

/// How long to wait before the journal-line eviction scan. It is a full scan
/// of `journal_lines` that competes with the first sync for Ditto, so it must
/// not run while Books is opening. Zero runs it inline (tests).
@visibleForTesting
Duration accountingEvictionDelay = const Duration(seconds: 45);

/// Cloud pull subscriptions for GL + POS collections (mirrors
/// [ensureBranchCatalogCloudSubscriptions] for catalog data).
///
/// [ditto] is a [Ditto]; it is `dynamic` only so tests can pass a fake, as
/// [Ditto] is a final class. [userId] is the signed-in user, whose
/// businesses' journal lines are never evicted; it defaults to the user the
/// store was opened for.
Future<void> ensureAccountingCloudSubscriptions({
  required dynamic ditto,
  required String businessId,
  String? branchId,
  String? userId,
}) async {
  if (businessId.isEmpty) return;

  // Registrations pause between each other, so a business or branch switch
  // can land mid-loop. Its reset bumps the generation, and this loop stops
  // rather than subscribe the old scope's remaining collections (or let the
  // old journal_lines replace the new one's).
  final generation = _accountingSubscriptionGeneration;
  bool superseded() => generation != _accountingSubscriptionGeneration;

  for (final entry in accountingCloudSubscriptionSpecs(
    businessId: businessId,
    branchId: branchId,
  )) {
    if (superseded()) return _stopSuperseded(businessId);
    if (!_accountingSubscriptionKeys.add(entry.key)) continue;
    try {
      final prepared = prepareDqlSyncSubscription(entry.sql, entry.args);
      // Timed, so a registration that blocks the UI thread is named in the
      // stall trail (`ui_stall` telemetry, perf.log) instead of just freezing.
      final subscription = await PerfTrack.track(
        'books.subscribe:${entry.key.split('|').first}',
        () async => ditto.sync.registerSubscription(
          prepared.dql,
          arguments: prepared.arguments,
        ),
      );
      // The switch landed while this one registered: undo it.
      if (superseded()) {
        _cancelQuietly(subscription, entry.key);
        return _stopSuperseded(businessId);
      }
      debugPrint('[Accounting] cloud subscription registered ${entry.key}');
      if (entry.key.startsWith('journal_lines|')) {
        _replaceJournalLinesSubscription(entry.key, subscription);
      }
      // Let the UI isolate draw and take input before the next one.
      await Future<void>.delayed(accountingSubscriptionPace);
    } catch (e, st) {
      _accountingSubscriptionKeys.remove(entry.key);
      debugPrint(
        '[Accounting] cloud subscription failed ${entry.key}: $e\n'
        '${describeDqlSyncSubscriptionAttempt(entry.sql, entry.args)}\n'
        '$st',
      );
    }
  }

  final evictUser = userId ?? DittoSingleton.persistenceUserId;
  if (accountingEvictionDelay == Duration.zero) {
    await evictOtherBusinessesJournalLines(
      ditto: ditto,
      businessId: businessId,
      userId: evictUser,
      isCurrent: () => !superseded(),
    );
    return;
  }
  // Off the open path: bootstrap must not wait for, or compete with, a scan.
  unawaited(
    Future<void>.delayed(accountingEvictionDelay, () async {
      // A switch during the delay: this business's keep-set may leave out
      // the new one (a stale user_access), and EVICT would drop its lines,
      // unsynced ones included. The new business's own bootstrap evicts.
      if (superseded()) return _skipSupersededEviction(businessId);
      try {
        await evictOtherBusinessesJournalLines(
          ditto: ditto,
          businessId: businessId,
          userId: evictUser,
          isCurrent: () => !superseded(),
        );
      } catch (e) {
        debugPrint('[Accounting] deferred journal line eviction failed: $e');
      }
    }),
  );
}

void _stopSuperseded(String businessId) => debugPrint(
  '[Accounting] cloud subscriptions for $businessId superseded by a switch',
);

void _skipSupersededEviction(String businessId) => debugPrint(
  '[Accounting] journal line eviction for $businessId dropped: '
  'a business or branch switch superseded it',
);

void _cancelQuietly(dynamic subscription, String key) {
  try {
    subscription.cancel();
  } catch (e) {
    debugPrint('[Accounting] cloud subscription cancel failed $key: $e');
  }
}

void _replaceJournalLinesSubscription(String key, dynamic subscription) {
  final previous = _journalLinesSubscription;
  // The same key again (a manual refresh): keep both, so a switch cancels
  // every one of them.
  if (previous != null && previous.key == key) {
    previous.subscriptions.add(subscription);
    return;
  }
  _journalLinesSubscription = (key: key, subscriptions: [subscription]);
  if (previous == null) return;
  _accountingSubscriptionKeys.remove(previous.key);
  for (final old in previous.subscriptions) {
    try {
      old.cancel();
      debugPrint('[Accounting] cloud subscription cancelled ${previous.key}');
    } catch (e) {
      debugPrint('[Accounting] cloud subscription cancel failed: $e');
    }
  }
}

/// What [ensureAccountingCloudSubscriptions] subscribes to.
@visibleForTesting
List<({String key, String sql, Map<String, dynamic> args})>
accountingCloudSubscriptionSpecs({
  required String businessId,
  String? branchId,
}) {
  final entries = <({String key, String sql, Map<String, dynamic> args})>[
    (
      key: 'chart_of_accounts|$businessId',
      sql:
          'SELECT * FROM chart_of_accounts '
          'WHERE businessId = :businessId OR business_id = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'journal_entries|$businessId',
      sql:
          'SELECT * FROM journal_entries '
          'WHERE businessId = :businessId OR business_id = :businessId',
      args: {'businessId': businessId},
    ),
    // This business's lines only. Every writer stamps businessId on a line
    // (data-connector backfilled the older ones), and an unscoped
    // subscription copied every business's lines to every till: Books then
    // scanned the whole platform's ledger on each refresh and froze.
    (
      key: 'journal_lines|$businessId',
      sql:
          'SELECT * FROM journal_lines '
          'WHERE businessId = :businessId OR business_id = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'bank_statement_lines|$businessId',
      sql: 'SELECT * FROM bank_statement_lines WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'accounting_settings|$businessId',
      sql: 'SELECT * FROM accounting_settings WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    // The months closed in Books. Without a subscription of its own a close
    // stayed on the computer it was made on.
    (
      key: 'fiscal_periods|$businessId',
      sql: 'SELECT * FROM fiscal_periods WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'accounting_audit_logs|$businessId',
      sql: 'SELECT * FROM accounting_audit_logs WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    // Invoices and bills, and the supplier payments made against bills.
    (
      key: 'accounting_documents|$businessId',
      sql: 'SELECT * FROM accounting_documents WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'bill_payments|$businessId',
      sql: 'SELECT * FROM bill_payments WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
    (
      key: 'accounting_recurring_schedules|$businessId',
      sql:
          'SELECT * FROM accounting_recurring_schedules '
          'WHERE businessId = :businessId',
      args: {'businessId': businessId},
    ),
  ];

  if (branchId != null && branchId.isNotEmpty) {
    // POS uses lowercase `completed` / `parked` (flipper_services/constants.dart).
    entries.add((
      key: 'transactions|$branchId',
      sql:
          'SELECT * FROM transactions WHERE branchId = :branchId '
          'AND (status = :completed OR status = :parked) '
          'AND subTotal > 0',
      args: {
        'branchId': branchId,
        'completed': 'completed',
        'parked': 'parked',
      },
    ));
    entries.add((
      key: 'transaction_items|$branchId',
      sql: 'SELECT * FROM transaction_items WHERE branchId = :branchId',
      args: {'branchId': branchId},
    ));
    // Canonical party stores shared with POS (Books contacts superset).
    entries.add((
      key: 'customers|$branchId',
      sql: 'SELECT * FROM customers WHERE branchId = :branchId',
      args: {'branchId': branchId},
    ));
    entries.add((
      key: 'suppliers|$branchId',
      sql: 'SELECT * FROM suppliers WHERE branchId = :branchId',
      args: {'branchId': branchId},
    ));
  }

  return entries;
}

final Set<String> _journalLinesEvictedFor = {};

/// Removes, from this device only, the journal lines an older build synced
/// for businesses the signed-in user does not belong to: those whose
/// `businessId`, or failing that `business_id`, names such a business,
/// unless the other field names one of theirs. Lines with neither stay: they
/// are not known to belong elsewhere. EVICT is local only, so a line not yet
/// uploaded would be lost; this device only writes lines for its user's
/// businesses, and those are never evicted.
@visibleForTesting
const evictOtherBusinessesJournalLinesDql =
    'EVICT FROM journal_lines '
    'WHERE ((businessId IS NOT MISSING AND businessId IS NOT NULL '
    "AND businessId != '' AND NOT (businessId IN :businessIds)) "
    "OR ((businessId IS MISSING OR businessId IS NULL OR businessId = '') "
    'AND business_id IS NOT MISSING AND business_id IS NOT NULL '
    "AND business_id != '')) "
    'AND (business_id IS MISSING OR business_id IS NULL '
    'OR NOT (business_id IN :businessIds))';

/// The businesses [userId] belongs to, from the local `user_access` doc the
/// business switcher reads. Null when it cannot be read.
Future<Set<String>?> _userBusinessIds(dynamic ditto, String? userId) async {
  if (userId == null || userId.isEmpty) return null;
  try {
    final rows = dittoQueryRows(
      await ditto.store.execute(
        'SELECT * FROM user_access WHERE _id = :id',
        arguments: {'id': userId},
      ),
    );
    final businesses = rows.isEmpty ? null : rows.first['businesses'];
    if (businesses is! List) return null;
    final ids = <String>{
      for (final b in businesses)
        if (b is Map && '${b['id'] ?? ''}'.isNotEmpty) '${b['id']}',
    };
    return ids.isEmpty ? null : ids;
  } catch (e) {
    debugPrint('[Accounting] user businesses unreadable: $e');
    return null;
  }
}

/// Runs once per business per process; the scoped subscription keeps the
/// evicted lines from coming back. Evicts nothing while [userId]'s
/// businesses are unknown, or when [isCurrent] says [businessId] is no
/// longer the one open (checked after the `user_access` read, so a switch
/// that lands during it also skips, and a later run can still evict).
///
/// [ditto] is a [Ditto], `dynamic` for tests (see
/// [ensureAccountingCloudSubscriptions]).
Future<void> evictOtherBusinessesJournalLines({
  required dynamic ditto,
  required String businessId,
  required String? userId,
  bool Function()? isCurrent,
}) async {
  if (businessId.isEmpty || _journalLinesEvictedFor.contains(businessId)) {
    return;
  }
  final keep = await _userBusinessIds(ditto, userId);
  if (keep == null) {
    debugPrint(
      '[Accounting] journal line eviction skipped: '
      'the user\'s businesses are unknown',
    );
    return;
  }
  if (isCurrent != null && !isCurrent()) {
    return _skipSupersededEviction(businessId);
  }
  if (!_journalLinesEvictedFor.add(businessId)) return;
  keep.add(businessId);
  final sw = Stopwatch()..start();
  try {
    await ditto.store.execute(
      evictOtherBusinessesJournalLinesDql,
      arguments: {'businessIds': keep.toList()},
    );
    debugPrint(
      '[Accounting] evicted other businesses\' journal lines '
      'in ${sw.elapsedMilliseconds}ms',
    );
  } catch (e) {
    _journalLinesEvictedFor.remove(businessId);
    debugPrint('[Accounting] journal line eviction failed: $e');
  }
}

/// Waits until chart of accounts rows replicate for [businessId] (or times out).
///
/// Books gates the shell on COA presence — journals and transactions can stream
/// in after the shell is visible.
///
/// [ditto] is a [Ditto], `dynamic` for tests (see
/// [ensureAccountingCloudSubscriptions]).
Future<bool> waitForChartOfAccountsReplication({
  required dynamic ditto,
  required String businessId,
  Duration? timeout,
}) async {
  if (businessId.isEmpty) return false;

  final effectiveTimeout = timeout ?? const Duration(seconds: 15);

  const pollInterval = Duration(milliseconds: 500);
  final deadline = DateTime.now().add(effectiveTimeout);
  debugPrint(
    '[Accounting] waiting for COA replication businessId=$businessId '
    'timeout=${effectiveTimeout.inSeconds}s',
  );

  while (DateTime.now().isBefore(deadline)) {
    try {
      final coa = await ditto.store.execute(
        'SELECT _id FROM chart_of_accounts '
        'WHERE businessId = :businessId OR business_id = :businessId LIMIT 1',
        arguments: {'businessId': businessId},
      );
      if (coa.items.isNotEmpty) {
        debugPrint('[Accounting] replication: chart_of_accounts present');
        return true;
      }
    } catch (e) {
      debugPrint('[Accounting] waitForChartOfAccountsReplication poll: $e');
    }
    await Future.delayed(pollInterval);
  }

  debugPrint('[Accounting] COA replication wait timed out');
  return false;
}

/// Waits for cloud replication to deliver GL/POS rows (or times out).
///
/// Returns `true` when at least one subscribed row is visible via DQL.
///
/// Books registers subscriptions then must not seed/read until the first
/// replication cycle completes — otherwise local seed races empty cloud state.
Future<bool> waitForAccountingReplication({
  required Ditto ditto,
  required String businessId,
  String? branchId,
  Duration? timeout,
}) async {
  if (businessId.isEmpty) return false;

  final effectiveTimeout = timeout ?? const Duration(seconds: 15);

  const pollInterval = Duration(milliseconds: 500);
  final deadline = DateTime.now().add(effectiveTimeout);
  debugPrint(
    '[Accounting] waiting for replication businessId=$businessId '
    'branchId=${branchId ?? "(none)"} timeout=${effectiveTimeout.inSeconds}s',
  );

  while (DateTime.now().isBefore(deadline)) {
    try {
      final coa = await ditto.store.execute(
        'SELECT _id FROM chart_of_accounts '
        'WHERE businessId = :businessId OR business_id = :businessId LIMIT 1',
        arguments: {'businessId': businessId},
      );
      if (coa.items.isNotEmpty) {
        debugPrint('[Accounting] replication: chart_of_accounts present');
        return true;
      }

      final journal = await ditto.store.execute(
        'SELECT _id FROM journal_entries '
        'WHERE businessId = :businessId OR business_id = :businessId LIMIT 1',
        arguments: {'businessId': businessId},
      );
      if (journal.items.isNotEmpty) {
        debugPrint('[Accounting] replication: journal_entries present');
        return true;
      }

      if (branchId != null && branchId.isNotEmpty) {
        final txns = await ditto.store.execute(
          'SELECT _id FROM transactions WHERE branchId = :branchId LIMIT 1',
          arguments: {'branchId': branchId},
        );
        if (txns.items.isNotEmpty) {
          debugPrint('[Accounting] replication: transactions present');
          return true;
        }
      }
    } catch (e) {
      debugPrint('[Accounting] waitForAccountingReplication poll: $e');
    }
    await Future.delayed(pollInterval);
  }

  debugPrint('[Accounting] replication wait timed out');
  return false;
}

/// Poll until at least one journal entry exists (post-restart / post-sync).
Future<bool> waitForJournalEntriesInDitto({
  required Ditto ditto,
  required String businessId,
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (businessId.isEmpty) return false;

  const pollInterval = Duration(milliseconds: 800);
  final deadline = DateTime.now().add(timeout);

  while (DateTime.now().isBefore(deadline)) {
    try {
      final result = await ditto.store.execute(
        'SELECT id FROM journal_entries '
        'WHERE businessId = :businessId OR business_id = :businessId LIMIT 1',
        arguments: {'businessId': businessId},
      );
      if (result.items.isNotEmpty) return true;
    } catch (e) {
      debugPrint('[Accounting] waitForJournalEntriesInDitto: $e');
    }
    await Future.delayed(pollInterval);
  }
  return false;
}
