import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/shared_store_observers.dart'
    show afterFirstPaint;
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// Ditto collection for tender lines / partial payments on a sale.
///
/// Capella writes these with [store.execute], but peers only receive documents
/// that match a [Sync.registerSubscription]. Without that subscription, Machine A
/// can record a partial payment that Machine B never sees — while the parent
/// `transactions` row still syncs (Layaway badge, totals).
const kTransactionPaymentRecordsCollection = 'transaction_payment_records';

const kTransactionPaymentRecordsAllSql =
    'SELECT * FROM $kTransactionPaymentRecordsCollection';

final Set<String> _paymentRecordsSyncSubscriptionKeys = <String>{};

/// Ensures collection-wide replication of payment records (idempotent).
///
/// Payment rows have no `branchId`; scoping by open ticket ids would require
/// re-registering on every park/collect. Collection-wide matches other
/// append-only Capella collections (e.g. shifts broad sync).
///
/// Registering is a synchronous FFI call on the UI isolate that took up to
/// 60 s on a till while Ditto synced, so it runs only after the screen has
/// painted ([afterFirstPaint]). Every caller gets that boundary: the Tickets
/// payment sums used to register here right after the first tickets arrived,
/// ahead of the paint the open-tickets stream waits for. Callers never wait
/// for it; local reads do not need the subscription.
void ensureTransactionPaymentRecordsSyncSubscription(dynamic ditto) {
  if (ditto == null) return;
  const key = 'transaction_payment_records|all';
  // Taken now, so callers before the paint schedule one registration.
  if (!_paymentRecordsSyncSubscriptionKeys.add(key)) return;
  unawaited(
    afterFirstPaint().then((_) {
      try {
        final prepared = prepareDqlSyncSubscription(
          kTransactionPaymentRecordsAllSql,
          null,
        );
        SharedSyncSubscriptions.register(
          ditto,
          prepared.dql,
          arguments: prepared.arguments,
        );
        talker.debug(
          'transaction_payment_records: registered sync subscription',
        );
      } catch (e, s) {
        // Let the next caller try again.
        _paymentRecordsSyncSubscriptionKeys.remove(key);
        talker.warning(
          'transaction_payment_records: sync subscription failed: $e\n$s',
        );
      }
    }),
  );
}

/// Test-only: clear the dedupe set so subscription registration can be asserted.
void resetTransactionPaymentRecordsSyncSubscriptionKeysForTest() {
  _paymentRecordsSyncSubscriptionKeys.clear();
}
