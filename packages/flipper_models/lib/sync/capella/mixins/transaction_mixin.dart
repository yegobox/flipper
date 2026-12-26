import 'dart:async';

import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_models/sync/sync_subscription_after_paint.dart';
import 'package:ditto_live/ditto_live.dart' show QueryResult;
import 'package:flipper_models/sync/utils/cart_line_doc_cache.dart';
import 'package:flipper_models/sync/utils/kitchen_orders_store.dart';
import 'package:flipper_models/sync/utils/local_store_indexes.dart';
import 'package:flipper_models/sync/utils/pending_subtotal_deltas.dart';
import 'package:flipper_models/helpers/default_sale_receipt_type.dart';
import 'package:flipper_models/helpers/pending_sale_cart_cleanup.dart';
import 'package:flipper_models/helpers/ticket_handover_mark.dart';
import 'package:flipper_models/helpers/ticket_resume_guard.dart';
import 'package:flipper_models/sync/interfaces/transaction_interface.dart';
import 'package:flipper_models/sync/utils/cart_line_seq_cache.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/models/transaction_with_items.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_models/utils/test_data/dummy_transaction_generator.dart';
import 'package:flipper_models/sync/capella/reference_data_ditto.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/transaction_payment_records_sync.dart';
import 'package:flipper_models/sync/transaction_query_helpers.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:synchronized/synchronized.dart';
import 'package:talker/talker.dart';
import 'package:flipper_models/helperModels/sale_completion_helpers.dart';
import 'package:flipper_models/helperModels/sale_device_id.dart';
import 'package:flipper_models/sync/utils/rra_sar_sequence.dart';
import 'package:flipper_models/sync/utils/sale_line_pricing.dart';
import 'package:flipper_models/sync/utils/ticket_reference_sequence.dart';
import 'package:flipper_models/helpers/sale_exchange.dart';
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// Serialize pending-cart ensure for a single (branch, type, expense) slot.
final Map<String, Lock> _pendingCartScopeLocks = {};

String _pendingCartLockKey(
  String branchId,
  String transactionType,
  bool isExpense,
) => '$branchId|$transactionType|$isExpense';

Lock _lockForPendingCartScope(
  String branchId,
  String transactionType,
  bool isExpense,
) {
  final key = _pendingCartLockKey(branchId, transactionType, isExpense);
  return _pendingCartScopeLocks.putIfAbsent(key, Lock.new);
}

bool _boolFromDitto(dynamic value) {
  if (value == null) return false;
  if (value is bool) return value;
  if (value is String) return value.toLowerCase() == 'true';
  return false;
}

/// Sale / purchase POS carts only (matches [pendingTransaction] query intent).
bool _isPosCartTransactionType(String? transactionType) {
  if (transactionType == null) return false;
  return transactionType == TransactionType.sale ||
      transactionType == TransactionType.purchase;
}

bool _dittoRowStatusIsPending(Map<String, dynamic> data) {
  final s = data['status'];
  if (s == null) return false;
  if (s is String) return s == PENDING;
  return false;
}

/// Prefer explicit `id` (UUID) over Ditto's auto-generated `_id`.
String? _dittoDocumentId(Map<String, dynamic> data) {
  final id = data['id']?.toString();
  if (id != null && id.isNotEmpty) return id;
  return data['_id']?.toString();
}

/// How long an empty pending-cart query must stay empty before we accept that
/// the cart really left and mint a replacement.
///
/// Minting on a transient empty is destructive — the new row wins the query's
/// `ORDER BY lastTouched DESC` and orphans the lines already on the old id.
const int _pendingCartEmptySettleMs = 750;

/// How long the POS's shared observers (the cart, open tickets) stay
/// registered after the POS stops listening. Registering one again can block
/// a busy till for minutes, so a cashier who opens Books or Settings and comes
/// back within this should not pay for it; an idle observer costs Ditto one
/// small query per matching write.
const Duration _posObserverLinger = Duration(minutes: 5);

/// How many times [CapellaTransactionMixin.pendingTransaction] reads its first
/// cart before falling back to [CapellaTransactionMixin.manageTransaction].
/// A stream that joins the shared cart observer gets no initial result from
/// Ditto, so this read is its only way to the cart until the next write.
const int _pendingSeedAttempts = 3;

/// Wait before the next seed read; the n-th retry waits n times this.
const Duration _pendingSeedRetryDelay = Duration(milliseconds: 250);

/// Scopes whose resumed tickets were already swept back to PARKED in this
/// process — see [CapellaTransactionMixin.reparkOrphanedResumedTickets]. Keyed
/// by [_resumedTicketSweepKey].
final Set<String> _resumedTicketSweepDone = <String>{};

/// One key for the sweep and the resume marker. The sweep only touches rows
/// on [deviceId] (the sale device id, which embeds the user), and both paths
/// resolve it the same way; the agent id does not work as a key, because the
/// sweep reads it off the box (null early in a session) while resume gets it
/// from its caller, so a resume could fail to suppress the sweep.
String _resumedTicketSweepKey(String branchId, String deviceId) =>
    '$branchId|$deviceId';

/// Per-cart `itemSeq` high-water marks, so adding a line is O(1) instead of
/// asking the store how many lines the cart already has.
final CartLineSeqCache _cartLineSeqCache = CartLineSeqCache();

mixin CapellaTransactionMixin implements TransactionInterface {
  Repository get repository;
  Talker get talker;
  DittoService get dittoService => DittoService.instance;

  /// The Ditto instance; tests hand in a fake here (as the other Capella
  /// mixins do).
  dynamic get dittoHandle => dittoService.dittoInstance;

  /// True when [priorRow] is the active Ditto POS cart for this device/agent
  /// (matches [pendingTransaction] filters) and was still [PENDING] before update.
  Future<bool> _priorRowWasActivePosPendingCart(
    Map<String, dynamic> priorRow,
  ) async {
    if (priorRow['status'] != PENDING) return false;
    if (!_isPosCartTransactionType(priorRow['transactionType'] as String?)) {
      return false;
    }
    final branchId = priorRow['branchId'] as String?;
    if (branchId == null || branchId.isEmpty) return false;

    final saleDeviceId = await resolveSaleDeviceId();
    final rowDevice = priorRow['deviceId'] as String?;
    if (rowDevice != saleDeviceId) return false;

    final currentAgent = ProxyService.box.getUserId();
    final rowAgent = priorRow['agentId'] as String?;
    if (currentAgent != null && rowAgent != null && rowAgent != currentAgent) {
      return false;
    }
    return true;
  }

  /// Ensures exactly one pending row exists for this cart scope (serialized per scope).
  Future<void> _ensureNextPendingCartIfNeeded({
    required String branchId,
    required String transactionType,
    required bool isExpense,
  }) async {
    final lock = _lockForPendingCartScope(branchId, transactionType, isExpense);
    await lock.synchronized(() async {
      final existing = await _findPendingCartUnlocked(
        branchId: branchId,
        transactionType: transactionType,
        isExpense: isExpense,
      );
      if (existing != null) return;

      talker.warning(
        'No local pending row found for branch=$branchId '
        'type=$transactionType isExpense=$isExpense — creating a new one. '
        'If a pending transaction already exists remotely but has not synced '
        'yet, this mints a second transaction id and orphans any cart lines '
        'already optimistically added against the old one.',
      );
      // Unlocked body — we already hold [_lockForPendingCartScope].
      await _findOrCreateTransactionUnlocked(
        transactionType: transactionType,
        isExpense: isExpense,
        branchId: branchId,
        status: PENDING,
      );
    });
  }

  /// Look up the device/agent pending cart without creating. Caller must hold
  /// [_lockForPendingCartScope] when used around a create.
  Future<ITransaction?> _findPendingCartUnlocked({
    required String branchId,
    required String transactionType,
    required bool isExpense,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return null;

    final saleDeviceId = await resolveSaleDeviceId();
    final agentId = ProxyService.box.getUserId();
    final args = <String, dynamic>{
      'branchId': branchId,
      'status': PENDING,
      'transactionType': transactionType,
      'isExpense': isExpense,
      'deviceId': saleDeviceId,
    };
    var pendingQuery =
        "SELECT * FROM transactions WHERE branchId = :branchId AND status = :status AND transactionType = :transactionType AND isExpense = :isExpense AND deviceId = :deviceId";
    if (agentId != null) {
      pendingQuery += " AND agentId = :agentId";
      args['agentId'] = agentId;
    }
    pendingQuery += " ORDER BY createdAt DESC";

    final result = await ditto.store.execute(pendingQuery, arguments: args);
    if (result.items.isEmpty) return null;
    final data = Map<String, dynamic>.from(result.items.first.value);
    final txn = _convertFromDittoDocument(data);
    if (txn.status != PENDING) return null;
    return txn;
  }

  @override
  Stream<List<ITransaction>> transactionsStream({
    String? status,
    String? transactionType,
    String? branchId,
    bool isCashOut = false,
    String? id,
    required bool removeAdjustmentTransactions,
    FilterType? filterType,
    bool includePending = false,
    DateTime? startDate,
    DateTime? endDate,
    bool forceRealData = true,
    bool includeParked = false,
    required bool skipOriginalTransactionCheck,
    bool includeZeroSubTotal = false,
    bool rethrowErrors = false,
  }) {
    if (!forceRealData) {
      return Stream.value(
        DummyTransactionGenerator.generateDummyTransactions(
          count: 100,
          branchId: branchId ?? "1",
          status: status,
          transactionType: transactionType,
        ),
      );
    }

    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized:13');
        if (rethrowErrors) {
          return Stream.error(StateError('Ditto not initialized'));
        }
        return Stream.value([]);
      }

      final preparedTx = prepareDqlSyncSubscription(
        "SELECT * FROM transactions WHERE branchId = :branchId",
        {'branchId': branchId},
      );
      registerSyncSubscriptionAfterFirstPaint(
        ditto,
        preparedTx.dql,
        arguments: preparedTx.arguments,
        label: 'transactionsStream',
      );

      // Build SQL WHERE clause conditions
      final List<String> whereClauses = [];
      final Map<String, dynamic> arguments = {};

      // Add agentId filter
      final agentId = ProxyService.box.getUserId()!;
      whereClauses.add('agentId = :agentId');
      arguments['agentId'] = agentId;
      if (includePending && includeParked) {
        whereClauses.add(
          '(status = :status OR status = :pendingStatus OR status = :parkedStatus OR status = :waitingMomoStatus)',
        );
        arguments['status'] = status ?? COMPLETE;
        arguments['pendingStatus'] = PENDING;
        arguments['parkedStatus'] = PARKED;
        arguments['waitingMomoStatus'] = WAITING_MOMO_COMPLETE;
      } else if (includePending) {
        // Include both COMPLETE and PENDING statuses
        whereClauses.add('(status = :status OR status = :pendingStatus)');
        arguments['status'] = status ?? COMPLETE;
        arguments['pendingStatus'] = PENDING;
      } else if (includeParked) {
        // Include both COMPLETE and PARKED statuses
        whereClauses.add(
          '(status = :status OR status = :parkedStatus OR status = :waitingMomoStatus)',
        );
        arguments['status'] = status ?? COMPLETE;
        arguments['parkedStatus'] = PARKED;
        arguments['waitingMomoStatus'] = WAITING_MOMO_COMPLETE;
      } else {
        // Only include the specified status (default COMPLETE). When that
        // resolves to COMPLETE, also OR in the Ticket Review + Handover
        // workflow's two intermediate statuses — money/tax already landed at
        // payment time for those rows, only Tickets-list visibility is
        // deferred. Harmless no-op for businesses that never write them.
        final effectiveStatus = status ?? COMPLETE;
        // Under the deferred-completion model (workflow ON), pendingReview /
        // awaitingHandover are PAID-but-UNSIGNED (tax + receipt land at handover),
        // so they must NOT appear in fiscal/completed reports until they reach
        // COMPLETE. When the workflow is off they never occur; the OR is kept for
        // any legacy rows signed at payment time.
        final deferReviewRows =
            ProxyService.settings.enableTicketReviewWorkflow;
        if (effectiveStatus == COMPLETE && !deferReviewRows) {
          whereClauses.add(
            '(status = :status OR status = :pendingReviewStatus OR status = :awaitingHandoverStatus)',
          );
          arguments['status'] = effectiveStatus;
          arguments['pendingReviewStatus'] = PENDING_REVIEW;
          arguments['awaitingHandoverStatus'] = AWAITING_HANDOVER;
        } else {
          whereClauses.add('status = :status');
          arguments['status'] = effectiveStatus;
        }
      }

      // SubTotal filter
      if (!includeZeroSubTotal) {
        whereClauses.add('subTotal > 0');
      }

      // Original transaction check
      if (!skipOriginalTransactionCheck) {
        whereClauses.add('isOriginalTransaction = :isOriginal');
        arguments['isOriginal'] = true;
      }

      // ID filter (Ditto may key row as `id` and/or `_id`)
      if (id != null) {
        whereClauses.add('(id = :id OR _id = :id)');
        arguments['id'] = id;
      }

      // Branch ID filter
      if (branchId != null) {
        whereClauses.add('branchId = :branchId');
        arguments['branchId'] = branchId;
      }

      // Cash out / expense filter
      if (isCashOut) {
        whereClauses.add('isExpense = :isExpense');
        arguments['isExpense'] = true;
      }

      // Remove adjustment transactions
      if (removeAdjustmentTransactions) {
        whereClauses.add('transactionType != :adjustmentType');
        arguments['adjustmentType'] = 'Adjustment';
      }

      // Transaction type filter
      if (transactionType != null) {
        whereClauses.add('transactionType = :transactionType');
        arguments['transactionType'] = transactionType;
      }

      // Filter type handling (maps to 'type' field in database)
      if (filterType != null) {
        whereClauses.add('type = :filterType');
        arguments['filterType'] = filterType.name;
      }

      // Date filtering
      if (startDate != null && endDate != null) {
        final localStartDate = DateTime(
          startDate.year,
          startDate.month,
          startDate.day,
        );
        final localEndDate = DateTime(
          endDate.year,
          endDate.month,
          endDate.day,
          23,
          59,
          59,
          999,
        );
        whereClauses.add('createdAt >= :startDate AND createdAt <= :endDate');
        arguments['startDate'] = localStartDate.toIso8601String();
        arguments['endDate'] = localEndDate.toIso8601String();
      } else if (startDate != null) {
        final localStartDate = DateTime(
          startDate.year,
          startDate.month,
          startDate.day,
        );
        whereClauses.add('createdAt >= :startDate');
        arguments['startDate'] = localStartDate.toIso8601String();
      } else if (endDate != null) {
        final localEndDate = DateTime(
          endDate.year,
          endDate.month,
          endDate.day,
          23,
          59,
          59,
          999,
        );
        whereClauses.add('createdAt <= :endDate');
        arguments['endDate'] = localEndDate.toIso8601String();
      }

      final whereClause = whereClauses.join(' AND ');
      final query =
          'SELECT * FROM transactions WHERE $whereClause ORDER BY createdAt DESC';

      talker.info('Capella Ditto Query: $query');
      talker.info('Capella Ditto Arguments: $arguments');

      // Registering a Ditto observer is a synchronous FFI call on the UI
      // isolate that blocked tills for seconds (obs-open:transactionsStream
      // 4.6 s on returning to POS) while Ditto synced. So it is shared per
      // query and kept a while after the last listener leaves (a return to
      // POS joins the registered one), registered only on the first listen,
      // and seeded by an async `store.execute` because a joiner gets no
      // initial result.
      dynamic observer;
      var cancelled = false;

      // Set once rows (from a read or the observer) reached this stream: a
      // later setup failure then adds no empty list or error over them.
      var delivered = false;

      // Set once the observer has delivered to this stream. A read still in
      // flight then holds rows no newer than the observer's (older ones if a
      // write landed while it was read), so it is dropped.
      var observed = false;

      List<ITransaction> convertItems(dynamic queryResult) {
        final transactions = <ITransaction>[];
        for (final item in queryResult.items) {
          try {
            final transactionData = Map<String, dynamic>.from(item.value);
            transactions.add(_convertFromDittoDocument(transactionData));
          } catch (e) {
            talker.error('Error converting transaction: $e');
          }
        }
        talker.info(
          'Capella Transaction stream returned: ${transactions.length} records',
        );
        return transactions;
      }

      late final StreamController<List<ITransaction>> controller;
      controller = StreamController<List<ITransaction>>.broadcast(
        onListen: () {
          // A failed step answers an empty list (or the error) only while
          // nothing has reached the stream: once rows have, either would make
          // them look gone until the next change.
          var answered = false;
          void fail(Object e, StackTrace s) {
            talker.error('Error in transactionsStream setup: $e');
            if (cancelled || controller.isClosed || delivered || answered) {
              return;
            }
            answered = true;
            if (rethrowErrors) {
              controller.addError(e, s);
            } else {
              controller.add(const <ITransaction>[]);
            }
          }

          Future<void> emitSnapshot() async {
            try {
              final snapshot = await ditto.store.execute(
                query,
                arguments: arguments,
              );
              if (cancelled || controller.isClosed || observed) return;
              delivered = true;
              controller.add(convertItems(snapshot));
            } catch (e, s) {
              fail(e, s);
            }
          }

          unawaited(() async {
            if (cancelled || controller.isClosed) return;
            // Rows first, observer after the screen has painted: the
            // registration is a blocking FFI call (3 s to 11 s on tills while
            // Ditto syncs). A failed read still goes on to register, so later
            // writes reach the stream.
            await emitSnapshot();
            await afterFirstPaint();
            if (cancelled || controller.isClosed) return;
            final SharedStoreObserver live;
            try {
              observer = live = sharedStoreObservers.register(
                ditto: ditto,
                name: 'transactionsStream',
                collection: 'transactions',
                query: query,
                arguments: arguments,
                linger: _posObserverLinger,
                onChange: (dynamic queryResult) {
                  if (cancelled || controller.isClosed) return;
                  observed = true;
                  delivered = true;
                  controller.add(convertItems(queryResult));
                },
              );
            } catch (e, s) {
              fail(e, s);
              return;
            }
            // A new observer gets Ditto's current result. A joined one sends
            // nothing until the next change, so a change between the first
            // read and now is read here (dropped if the observer delivers
            // first).
            if (live.joined) await emitSnapshot();
          }());
        },
        onCancel: () async {
          cancelled = true;
          await cancelDittoStoreObserver(observer);
          if (!controller.isClosed) {
            await controller.close();
          }
        },
      );

      return controller.stream;
    } catch (e, s) {
      talker.error('Error in transactionsStream: $e');
      if (rethrowErrors) return Stream.error(e, s);
      return Stream.value([]);
    }
  }

  @override
  Stream<List<ITransaction>> openPosTicketsTransactionsStream({
    String? branchId,
    required bool removeAdjustmentTransactions,
    required bool forceRealData,
    required bool skipOriginalTransactionCheck,
    bool restrictToCurrentAgent = true,
    bool includeResumed = false,
  }) {
    if (!forceRealData) {
      return Stream.value(
        DummyTransactionGenerator.generateDummyTransactions(
          count: 20,
          branchId: branchId ?? '1',
          status: PARKED,
        ),
      );
    }

    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized: openPosTicketsTransactionsStream');
        return Stream.value([]);
      }

      final whereClauses = <String>[];
      final arguments = <String, dynamic>{};

      if (restrictToCurrentAgent) {
        final agentId = ProxyService.box.getUserId()!;
        whereClauses.add('agentId = :agentId');
        arguments['agentId'] = agentId;
      }

      // A resumed ticket is PENDING (see [resumeSaleTicketFast]); its ticket
      // name is what tells it apart from a plain cart. An empty name is dropped
      // in [convertItems] — DQL treats a missing field as neither null nor ''.
      whereClauses.add(
        includeResumed
            ? '(status = :waiting OR status = :parked OR status = :inProgress '
                  'OR status = :awaitingHandover OR status = :pending)'
            : '(status = :waiting OR status = :parked OR status = :inProgress OR status = :awaitingHandover)',
      );
      if (includeResumed) arguments['pending'] = PENDING;
      arguments['waiting'] = WAITING;
      arguments['parked'] = PARKED;
      arguments['inProgress'] = IN_PROGRESS;
      // Ticket Review + Handover workflow: a reviewed ticket stays visible in
      // the normal Tickets list (not `pendingReview`, which only shows in the
      // Review Queue). Harmless no-op for businesses that never write this status.
      arguments['awaitingHandover'] = AWAITING_HANDOVER;

      whereClauses.add('subTotal > 0');

      if (!skipOriginalTransactionCheck) {
        whereClauses.add('isOriginalTransaction = :isOriginal');
        arguments['isOriginal'] = true;
      }

      if (branchId != null) {
        whereClauses.add('branchId = :branchId');
        arguments['branchId'] = branchId;
      }

      if (removeAdjustmentTransactions) {
        whereClauses.add('transactionType != :adjustmentType');
        arguments['adjustmentType'] = 'Adjustment';
      }

      final query =
          'SELECT * FROM transactions WHERE ${whereClauses.join(' AND ')} ORDER BY createdAt DESC';

      // Single-subscription + onListen (same pattern as personalGoalsStream):
      // a broadcast observer can fire before Riverpod subscribes and drop the
      // snapshot, so a freshly parked ticket never reaches the badge/list until
      // another store change. Register and seed only after the first listener.
      dynamic observer;
      var cancelled = false;
      var listenStarted = false;
      // Once rows are out, a failed setup step must not replace them with an
      // empty list: the till would show no tickets until the next change.
      var emitted = false;

      List<ITransaction> convertItems(dynamic queryResult) {
        final transactions = <ITransaction>[];
        for (final item in queryResult.items) {
          try {
            final transactionData = Map<String, dynamic>.from(item.value);
            if (_dittoRowStatusIsPending(transactionData) &&
                !isResumedPendingTicketRow(transactionData)) {
              continue;
            }
            // Handed over, but an older copy of the sale was saved over it.
            if (ticketHandoverWasUndone(transactionData)) {
              talker.warning(
                'Ticket ${transactionData['_id']} was handed over; completing '
                'it again',
              );
              unawaited(
                completeHandedOverTicketAgain(
                  ditto.store,
                  transactionData,
                ).catchError((Object e) {
                  talker.error('Handed-over ticket not completed again: $e');
                }),
              );
              continue;
            }
            transactions.add(_convertFromDittoDocument(transactionData));
          } catch (e) {
            talker.error('Error converting open ticket transaction: $e');
          }
        }
        return transactions;
      }

      late final StreamController<List<ITransaction>> controller;
      controller = StreamController<List<ITransaction>>(
        onListen: () {
          if (listenStarted) return;
          listenStarted = true;
          unawaited(() async {
            try {
              Future<void> emitIfOpen(dynamic queryResult) async {
                if (cancelled || controller.isClosed) return;
                controller.add(convertItems(queryResult));
                emitted = true;
              }

              Future<void> executeAndEmit() async {
                if (cancelled || controller.isClosed) return;
                final snapshot = await ditto.store.execute(
                  query,
                  arguments: arguments,
                );
                if (cancelled || controller.isClosed) return;
                controller.add(convertItems(snapshot));
                emitted = true;
              }

              if (cancelled || controller.isClosed) return;

              // Rows first, then the blocking registrations after the screen
              // has painted (each is a synchronous FFI call that took up to
              // 60 s on a till while Ditto syncs). The sync subscriptions
              // moved here from the top of the stream for the same reason:
              // local rows do not need them.
              try {
                await executeAndEmit();
              } catch (e, s) {
                talker.error('Open tickets first read failed: $e', s);
              }
              await afterFirstPaint();
              if (cancelled || controller.isClosed) return;

              // Syncing from peers is extra: a failed subscription must not
              // stop the local observer, or the till never hears a change.
              try {
                final preparedTx = prepareDqlSyncSubscription(
                  'SELECT * FROM transactions WHERE branchId = :branchId',
                  {'branchId': branchId},
                );
                SharedSyncSubscriptions.register(
                  ditto,
                  preparedTx.dql,
                  arguments: preparedTx.arguments,
                );
                // Partial payments / PAID amounts live in this collection —
                // without a subscription peers see the ticket but not
                // installments.
                ensureTransactionPaymentRecordsSyncSubscription(ditto);
              } catch (e, s) {
                talker.error('Open tickets sync subscription failed: $e', s);
              }
              if (cancelled || controller.isClosed) return;

              // Shared like the cart's observer: the Tickets badge and list
              // rebuild with the POS, and each rebuild used to register again.
              final live = sharedStoreObservers.register(
                ditto: ditto,
                name: 'openPosTicketsTransactionsStream',
                collection: 'transactions',
                query: query,
                arguments: arguments,
                linger: _posObserverLinger,
                onChange: (queryResult) {
                  unawaited(emitIfOpen(queryResult));
                },
              );

              observer = live;
              // A joined observer sends nothing until the next change, so
              // read again for a change between the first read and now.
              if (live.joined) await executeAndEmit();
            } catch (e, s) {
              talker.error(
                'Error in openPosTicketsTransactionsStream setup: $e',
                s,
              );
              if (!emitted && !cancelled && !controller.isClosed) {
                controller.add(const <ITransaction>[]);
              }
            }
          }());
        },
        onCancel: () async {
          cancelled = true;
          await cancelDittoStoreObserver(observer);
          if (!controller.isClosed) {
            await controller.close();
          }
        },
      );

      return controller.stream;
    } catch (e) {
      talker.error('Error in openPosTicketsTransactionsStream: $e');
      return Stream.value([]);
    }
  }

  /// Ticket Review + Handover workflow: tickets awaiting reviewer sign-off
  /// (`pendingReview`). Deliberately excluded from
  /// [openPosTicketsTransactionsStream] — these only show here, in the
  /// Review Queue, until a Reviewer confirms the declared payment.
  @override
  Stream<List<ITransaction>> reviewQueueTransactionsStream({
    String? branchId,
    required bool removeAdjustmentTransactions,
    required bool forceRealData,
    required bool skipOriginalTransactionCheck,
  }) {
    if (!forceRealData) {
      return Stream.value(const <ITransaction>[]);
    }

    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized: reviewQueueTransactionsStream');
        return Stream.value([]);
      }

      // Peers' tickets need the branch subscription, but registering froze
      // the Review Queue before its first frame (#1047); local rows do not
      // need it, so it waits for the paint.
      final preparedTx = prepareDqlSyncSubscription(
        'SELECT * FROM transactions WHERE branchId = :branchId',
        {'branchId': branchId},
      );
      registerSyncSubscriptionAfterFirstPaint(
        ditto,
        preparedTx.dql,
        arguments: preparedTx.arguments,
        label: 'reviewQueueTransactionsStream',
      );
      ensureTransactionPaymentRecordsSyncSubscription(ditto);

      final whereClauses = <String>['status = :pendingReview'];
      final arguments = <String, dynamic>{'pendingReview': PENDING_REVIEW};

      whereClauses.add('subTotal > 0');

      if (!skipOriginalTransactionCheck) {
        whereClauses.add('isOriginalTransaction = :isOriginal');
        arguments['isOriginal'] = true;
      }

      if (branchId != null) {
        whereClauses.add('branchId = :branchId');
        arguments['branchId'] = branchId;
      }

      if (removeAdjustmentTransactions) {
        whereClauses.add('transactionType != :adjustmentType');
        arguments['adjustmentType'] = 'Adjustment';
      }

      final query =
          'SELECT * FROM transactions WHERE ${whereClauses.join(' AND ')} ORDER BY createdAt DESC';

      talker.debug(
        '[ticket_review_workflow] reviewQueueTransactionsStream: '
        'branchId=$branchId query="$query" arguments=$arguments',
      );

      dynamic observer;
      var cancelled = false;
      var listenStarted = false;
      var emitted = false;

      List<ITransaction> convertItems(dynamic queryResult) {
        final transactions = <ITransaction>[];
        for (final item in queryResult.items) {
          try {
            final transactionData = Map<String, dynamic>.from(item.value);
            transactions.add(_convertFromDittoDocument(transactionData));
          } catch (e) {
            talker.error('Error converting review-queue transaction: $e');
          }
        }
        talker.debug(
          '[ticket_review_workflow] reviewQueueTransactionsStream: '
          'raw_docs=${queryResult.items.length} converted=${transactions.length} '
          'ids=${transactions.map((t) => t.id).toList()}',
        );
        return transactions;
      }

      late final StreamController<List<ITransaction>> controller;
      controller = StreamController<List<ITransaction>>(
        onListen: () {
          if (listenStarted) return;
          listenStarted = true;
          unawaited(() async {
            try {
              Future<void> emitIfOpen(dynamic queryResult) async {
                if (cancelled || controller.isClosed) return;
                controller.add(convertItems(queryResult));
                emitted = true;
              }

              Future<void> executeAndEmit() async {
                if (cancelled || controller.isClosed) return;
                final snapshot = await ditto.store.execute(
                  query,
                  arguments: arguments,
                );
                if (cancelled || controller.isClosed) return;
                controller.add(convertItems(snapshot));
                emitted = true;
              }

              if (cancelled || controller.isClosed) return;

              // Rows first, then the blocking registration after the screen
              // has painted. Registering is a synchronous FFI call: on a
              // Windows till it froze the sales screen for 13 s on the way
              // back from Books, and a branch switch reopened it again.
              try {
                await executeAndEmit();
              } catch (e, s) {
                talker.error('Review queue first read failed: $e', s);
              }
              await afterFirstPaint();
              if (cancelled || controller.isClosed) return;

              // Shared and kept for a while, like the open-tickets observer:
              // the POS banner is rebuilt every time the sales screen
              // mounts, and each rebuild used to register again.
              final live = sharedStoreObservers.register(
                ditto: ditto,
                name: 'reviewQueueTransactionsStream',
                collection: 'transactions',
                query: query,
                arguments: arguments,
                linger: _posObserverLinger,
                onChange: (queryResult) {
                  unawaited(emitIfOpen(queryResult));
                },
              );
              observer = live;
              // A joined observer sends nothing until the next change, so
              // read again for a change between the first read and now.
              if (live.joined) await executeAndEmit();
            } catch (e, s) {
              talker.error(
                'Error in reviewQueueTransactionsStream setup: $e',
                s,
              );
              if (!emitted && !cancelled && !controller.isClosed) {
                controller.add(const <ITransaction>[]);
              }
            }
          }());
        },
        onCancel: () async {
          cancelled = true;
          await cancelDittoStoreObserver(observer);
          if (!controller.isClosed) {
            await controller.close();
          }
        },
      );

      return controller.stream;
    } catch (e) {
      talker.error('Error in reviewQueueTransactionsStream: $e');
      return Stream.value([]);
    }
  }

  /// Convert Ditto document to ITransaction model
  ITransaction _convertFromDittoDocument(Map<String, dynamic> data) {
    DateTime? parseDateTime(dynamic value) {
      if (value == null) return null;
      if (value is String) return DateTime.parse(value);
      if (value is DateTime) return value;
      return null;
    }

    double? parseDouble(dynamic value) {
      if (value == null) return null;
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value);
      return null;
    }

    int? parseInt(dynamic value) {
      if (value == null) return null;
      if (value is int) return value;
      if (value is String) return int.tryParse(value);
      return null;
    }

    bool? parseBool(dynamic value) {
      if (value == null) return null;
      if (value is bool) return value;
      if (value is String) return value.toLowerCase() == 'true';
      return null;
    }

    return ITransaction(
      agentId: data['agentId']?.toString() ?? ProxyService.box.getUserId()!,
      attributedAgentUserId: data['attributedAgentUserId'] as String?,
      agentCommissionType: data['agentCommissionType'] as String?,
      agentCommissionValue: parseDouble(data['agentCommissionValue']),
      agentCommissionAmount: parseDouble(data['agentCommissionAmount']),
      reviewedBy: data['reviewedBy'] as String?,
      reviewedAt: parseDateTime(data['reviewedAt']),
      handoverBy: data['handoverBy'] as String?,
      handoverAt: parseDateTime(data['handoverAt']),
      id: _dittoDocumentId(data),
      reference: data['reference'],
      categoryId: data['categoryId'],
      transactionNumber: data['transactionNumber'],
      branchId: data['branchId'],
      status: data['status'],
      transactionType: data['transactionType'],
      subTotal: parseDouble(data['subTotal']),
      paymentType: data['paymentType'],
      cashReceived: parseDouble(data['cashReceived']),
      customerChangeDue: parseDouble(data['customerChangeDue']),
      createdAt: parseDateTime(data['createdAt']),
      receiptType: data['receiptType'],
      updatedAt: parseDateTime(data['updatedAt']),
      customerId: data['customerId'],
      customerType: data['customerType'],
      note: data['note'],
      lastTouched: parseDateTime(data['lastTouched']),
      supplierId: parseInt(data['supplierId']),
      ebmSynced: parseBool(data['ebmSynced']),
      isIncome: parseBool(data['isIncome']),
      isExpense: parseBool(data['isExpense']),
      isRefunded: parseBool(data['isRefunded']),
      refundedAmount: parseDouble(data['refundedAmount']),
      refundReason: data['refundReason'] as String?,
      refundMethod: data['refundMethod'] as String?,
      customerName: data['customerName'],
      customerTin: data['customerTin'],
      remark: data['remark'],
      customerBhfId: data['customerBhfId'],
      sarTyCd: data['sarTyCd'],
      receiptNumber: parseInt(data['receiptNumber']),
      totalReceiptNumber: parseInt(data['totalReceiptNumber']),
      invoiceNumber: parseInt(data['invoiceNumber']),
      isDigitalReceiptGenerated: parseBool(data['isDigitalReceiptGenerated']),
      receiptPrinted: parseBool(data['receiptPrinted']),
      receiptFileName: data['receiptFileName'],
      currentSaleCustomerPhoneNumber: data['currentSaleCustomerPhoneNumber'],
      sarNo: data['sarNo'],
      orgSarNo: data['orgSarNo'],
      shiftId: data['shiftId'],
      isLoan: parseBool(data['isLoan']),
      dueDate: parseDateTime(data['dueDate']),
      isAutoBilled: parseBool(data['isAutoBilled']),
      nextBillingDate: parseDateTime(data['nextBillingDate']),
      billingFrequency: data['billingFrequency'],
      billingAmount: parseDouble(data['billingAmount'])?.toDouble(),
      totalInstallments: parseInt(data['totalInstallments']),
      paidInstallments: parseInt(data['paidInstallments']),
      lastBilledDate: parseDateTime(data['lastBilledDate']),
      originalLoanAmount: parseDouble(data['originalLoanAmount'])?.toDouble(),
      remainingBalance: parseDouble(data['remainingBalance'])?.toDouble(),
      lastPaymentDate: parseDateTime(data['lastPaymentDate']),
      lastPaymentAmount: parseDouble(data['lastPaymentAmount'])?.toDouble(),
      originalTransactionId: data['originalTransactionId'],
      isOriginalTransaction: parseBool(data['isOriginalTransaction']),
      exchangeId: data['exchangeId'] as String?,
      purchaseCodeSkipped: parseBool(data['purchaseCodeSkipped']),
      taxAmount: parseDouble(data['taxAmount'])?.toDouble(),
      numberOfItems: parseInt(data['numberOfItems']),
      discountAmount: parseDouble(data['discountAmount'])?.toDouble(),
      customerPhone: data['customerPhone'],
      ticketName: data['ticketName'],
      deviceId: data['deviceId'] as String?,
    );
  }

  @override
  Future<List<ITransaction>> transactions({
    DateTime? startDate,
    DateTime? endDate,
    String? status,
    String? transactionType,
    bool isCashOut = false,
    String? id,
    bool fetchRemote = false,
    FilterType? filterType,
    String? branchId,
    bool? isExpense = false,
    bool forceRealData = true,
    bool includeZeroSubTotal = false,
    bool includePending = false,
    bool includeParked = false,
    bool skipOriginalTransactionCheck = false,
    List<String>? receiptNumber,
    String? customerId,
    String? agentId,
    String? attributedAgentUserId,
    bool filterPeriodByCreatedAt = false,
  }) async {
    if (!forceRealData) {
      return DummyTransactionGenerator.generateDummyTransactions(
        count: 100,
        branchId: branchId ?? "1",
        status: status,
        transactionType: transactionType,
      );
    }

    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized:14');
        return [];
      }

      // Pulls remote rows on new devices (commission / refresh) and keeps
      // peers' rows coming. A synchronous FFI call that can block the UI
      // isolate for seconds, so it waits for the paint; the local query below
      // does not need it. The fetchRemote re-reads wait for it instead.
      final syncSubscription = capellaTransactionsSyncSubscription(
        branchId: branchId,
        attributedAgentUserId: attributedAgentUserId,
      );
      var subscriptionRegistered = Future<void>.value();
      if (syncSubscription != null) {
        subscriptionRegistered = registerSyncSubscriptionAfterFirstPaint(
          ditto,
          syncSubscription.dql,
          arguments: syncSubscription.arguments,
          label: 'transactions',
        );
      }

      // Build SQL WHERE clause conditions
      final List<String> whereClauses = [];
      final Map<String, dynamic> arguments = {};

      // ID filter (highest priority)
      if (id != null) {
        whereClauses.add('_id = :id');
        arguments['id'] = id;
      } else {
        // Status filter - conditional based on includePending
        if (includePending && includeParked) {
          whereClauses.add(
            '(status = :status OR status = :pendingStatus OR status = :parkedStatus OR status = :waitingMomoStatus)',
          );
          arguments['status'] = status ?? COMPLETE;
          arguments['pendingStatus'] = PENDING;
          arguments['parkedStatus'] = PARKED;
          arguments['waitingMomoStatus'] = WAITING_MOMO_COMPLETE;
        } else if (includePending) {
          whereClauses.add('(status = :status OR status = :pendingStatus)');
          arguments['status'] = status ?? COMPLETE;
          arguments['pendingStatus'] = PENDING;
        } else if (includeParked) {
          whereClauses.add(
            '(status = :status OR status = :parkedStatus OR status = :waitingMomoStatus)',
          );
          arguments['status'] = status ?? COMPLETE;
          arguments['parkedStatus'] = PARKED;
          arguments['waitingMomoStatus'] = WAITING_MOMO_COMPLETE;
        } else {
          // Only include the specified status (default COMPLETE). When that
          // resolves to COMPLETE, also OR in the Ticket Review + Handover
          // workflow's two intermediate statuses (see the analogous branch in
          // [transactions] above for the full rationale).
          final effectiveStatus = status ?? COMPLETE;
          // See the analogous branch in [transactions]: under deferred completion
          // (workflow ON) pendingReview/awaitingHandover are paid-but-unsigned and
          // must stay out of fiscal/completed reports until they reach COMPLETE.
          final deferReviewRows =
              ProxyService.settings.enableTicketReviewWorkflow;
          if (effectiveStatus == COMPLETE && !deferReviewRows) {
            whereClauses.add(
              '(status = :status OR status = :pendingReviewStatus OR status = :awaitingHandoverStatus)',
            );
            arguments['status'] = effectiveStatus;
            arguments['pendingReviewStatus'] = PENDING_REVIEW;
            arguments['awaitingHandoverStatus'] = AWAITING_HANDOVER;
          } else {
            whereClauses.add('status = :status');
            arguments['status'] = effectiveStatus;
          }
        }

        // SubTotal filter
        if (!includeZeroSubTotal) {
          whereClauses.add('subTotal > 0');
        }

        // Original transaction check
        if (!skipOriginalTransactionCheck) {
          whereClauses.add('isOriginalTransaction = :isOriginal');
          arguments['isOriginal'] = true;
        }

        // Branch ID filter
        if (branchId != null) {
          whereClauses.add('branchId = :branchId');
          arguments['branchId'] = branchId;
        }

        // Cash out / expense filter
        if (isCashOut || isExpense == true) {
          whereClauses.add('isExpense = :isExpense');
          arguments['isExpense'] = true;
        } else if (isExpense == false) {
          whereClauses.add('(isExpense = :isExpense OR isExpense IS NULL)');
          arguments['isExpense'] = false;
        }

        // Transaction type filter
        if (transactionType != null) {
          whereClauses.add('transactionType = :transactionType');
          arguments['transactionType'] = transactionType;
        }

        // Filter type handling
        if (filterType != null) {
          whereClauses.add('type = :filterType');
          arguments['filterType'] = filterType.name;
        }

        // Customer ID filter
        if (customerId != null) {
          whereClauses.add('customerId = :customerId');
          arguments['customerId'] = customerId;
        }

        // Agent ID filter
        if (agentId != null) {
          whereClauses.add('agentId = :agentId');
          arguments['agentId'] = agentId;
        }

        // Sale agent attribution (commission reporting)
        if (attributedAgentUserId != null) {
          whereClauses.add('attributedAgentUserId = :attributedAgentUserId');
          arguments['attributedAgentUserId'] = attributedAgentUserId;
        }

        // Receipt number filter - check both invoiceNumber OR receiptNumber
        if (receiptNumber != null && receiptNumber.isNotEmpty) {
          final receiptPlaceholders = receiptNumber
              .asMap()
              .entries
              .map((e) => ':receipt${e.key}')
              .join(', ');
          final invoicePlaceholders = receiptNumber
              .asMap()
              .entries
              .map((e) => ':invoice${e.key}')
              .join(', ');

          // Match either invoiceNumber OR receiptNumber
          whereClauses.add(
            '(invoiceNumber IN ($invoicePlaceholders) OR receiptNumber IN ($receiptPlaceholders))',
          );

          // Bind values for both placeholders
          for (var i = 0; i < receiptNumber.length; i++) {
            arguments['receipt$i'] = receiptNumber[i];
            arguments['invoice$i'] = receiptNumber[i];
          }
        }

        // Date filtering
        final periodField = transactionsPeriodDateField(
          filterPeriodByCreatedAt: filterPeriodByCreatedAt,
        );
        if (startDate != null && endDate != null) {
          final localStartDate = DateTime(
            startDate.year,
            startDate.month,
            startDate.day,
          );
          final localEndDate = DateTime(
            endDate.year,
            endDate.month,
            endDate.day,
            23,
            59,
            59,
            999,
          );
          whereClauses.add(
            '$periodField >= :startDate AND $periodField <= :endDate',
          );
          arguments['startDate'] = localStartDate.toIso8601String();
          arguments['endDate'] = localEndDate.toIso8601String();
        } else if (startDate != null) {
          final localStartDate = DateTime(
            startDate.year,
            startDate.month,
            startDate.day,
          );
          whereClauses.add('$periodField >= :startDate');
          arguments['startDate'] = localStartDate.toIso8601String();
        } else if (endDate != null) {
          final localEndDate = DateTime(
            endDate.year,
            endDate.month,
            endDate.day,
            23,
            59,
            59,
            999,
          );
          whereClauses.add('$periodField <= :endDate');
          arguments['endDate'] = localEndDate.toIso8601String();
        }
      }

      final whereClause = whereClauses.join(' AND ');
      final query =
          'SELECT * FROM transactions WHERE $whereClause ORDER BY lastTouched DESC';

      talker.info('Capella Ditto Query (transactions): $query');
      talker.info('Capella Ditto Arguments: $arguments');

      Future<List<ITransaction>> runExecute() async {
        final queryResult = await ditto.store.execute(
          query,
          arguments: arguments,
        );
        final list = <ITransaction>[];
        for (final item in queryResult.items) {
          try {
            final transactionData = Map<String, dynamic>.from(item.value);
            list.add(_convertFromDittoDocument(transactionData));
          } catch (e) {
            talker.error('Error converting transaction: $e');
          }
        }
        return list;
      }

      var transactions = await runExecute();

      final shouldWaitForRemote = transactionsShouldWaitForRemoteSync(
        fetchRemote: fetchRemote,
        id: id,
        receiptNumber: receiptNumber,
        attributedAgentUserId: attributedAgentUserId,
      );
      if (transactions.isEmpty && shouldWaitForRemote) {
        // Replication starts only once the subscription is registered, which
        // waits for the paint (up to 2 s with no frame, e.g. a minimized
        // window). Time the re-reads from then, or they can all finish before
        // any row is pulled and a cold commission summary comes back empty.
        await subscriptionRegistered;
        talker.info(
          'transactions: empty on first fetch with fetchRemote — '
          'waiting for Ditto replication (600ms)',
        );
        await Future.delayed(const Duration(milliseconds: 600));
        transactions = await runExecute();
      }
      if (transactions.isEmpty && shouldWaitForRemote) {
        talker.info(
          'transactions: still empty — waiting for Ditto replication (1200ms)',
        );
        await Future.delayed(const Duration(milliseconds: 1200));
        transactions = await runExecute();
      }

      talker.info(
        'Capella transactions() returned: ${transactions.length} records',
      );
      return transactions;
    } catch (e, stackTrace) {
      talker.error('Error in transactions(): $e', stackTrace);
      return [];
    }
  }

  @override
  Future<void> addTransaction({required ITransaction transaction}) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for addTransaction');
      throw StateError('Ditto not initialized for addTransaction');
    }
    // Refund/credit copies must be in Ditto before items are attached.
    await ditto.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {'doc': _transactionToMap(transaction)},
    );
    await repository.upsert(transaction, skipDittoSync: true);
  }

  /// The branch's tax rates: Supabase first (capped at 4 s), seeding Ditto,
  /// then the Ditto copy when Supabase fails. `configurations` has no Ditto
  /// subscription, so reading Ditto first would miss rates changed on another
  /// device. Never Brick: a Brick read can wait behind a Turso Cloud pull,
  /// which left Tax Settings spinning. Local mode reads Ditto only.
  @override
  Future<List<Configurations>> taxes({required String branchId}) async {
    final ditto = dittoService.dittoInstance;
    return loadTaxConfigurations(
      localMode: LocalMode.isOn,
      fetchRemote: () => fetchTaxConfigurationRows(branchId),
      readLocal: () async => ditto == null
          ? const <Configurations>[]
          : readTaxConfigurationsFromDitto(ditto, branchId),
      readPending: () async => ditto == null
          ? const <String, PendingTaxRate>{}
          : readPendingTaxRatesFromDitto(ditto, branchId),
      writeLocal: (config) async {
        if (ditto == null) return;
        await writeTaxConfigurationToDitto(ditto, config);
      },
      log: talker.warning,
    );
  }

  /// Changes one rate; see [saveTaxRate]. Online only `tax_percentage` goes to
  /// Supabase. Offline the full row (tax type and branch intact) is queued
  /// through Brick. Local mode changes the Ditto doc only.
  @override
  Future<Configurations> saveTax({
    required String configId,
    required double taxPercentage,
  }) async {
    final ditto = dittoService.dittoInstance;
    return saveTaxRate(
      configId: configId,
      taxPercentage: taxPercentage,
      localMode: LocalMode.isOn,
      readLocal: () async =>
          ditto == null ? null : readTaxConfigurationFromDitto(ditto, configId),
      updateRemote: () => updateTaxPercentageRow(configId, taxPercentage),
      writeLocal: (config) async {
        if (ditto == null) return;
        await writeTaxConfigurationToDitto(ditto, config);
      },
      writeLocalPending: (config) async {
        if (ditto == null) return;
        await writeTaxConfigurationToDitto(
          ditto,
          config,
          pendingSince: DateTime.now(),
        );
      },
      queueRemote: (config) async {
        // Brick's offline queue retries it; writeLocal updates Ditto after.
        await repository.upsert<Configurations>(config, skipDittoSync: true);
      },
      log: talker.warning,
    );
  }

  @override
  FutureOr<Configurations?> getByTaxType({required String taxtype}) async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return null;

    final ditto = dittoService.dittoInstance;
    if (ditto != null) {
      try {
        final cached = await ditto.store.execute(
          'SELECT * FROM $configurationsCollection '
          'WHERE branchId = :branchId AND taxType = :taxType LIMIT 1',
          arguments: {'branchId': branchId, 'taxType': taxtype},
        );
        if (cached.items.isNotEmpty) {
          return configurationFromDittoDoc(
            Map<String, dynamic>.from(cached.items.first.value),
          );
        }
      } catch (e) {
        talker.warning('Ditto tax config read failed: $e');
      }
    }

    // Cache miss — `configurations` is server-owned, so fall through to
    // Supabase and seed Ditto. `taxConfigs` normally warms this at boot.
    try {
      final row = await Supabase.instance.client
          .from(configurationsCollection)
          .select()
          .eq('branch_id', branchId)
          .eq('tax_type', taxtype)
          .limit(1)
          .maybeSingle();
      if (row == null) return null;

      final config = configurationFromSupabaseRow(
        Map<String, dynamic>.from(row),
      );
      if (ditto != null) {
        await writeTaxConfigurationToDitto(ditto, config);
      }
      return config;
    } catch (e, st) {
      // A genuine lookup failure (network error, bad Ditto write, …) must not
      // look identical to "no configuration for this tax type" — callers like
      // `buildRequestData` rely on null meaning the latter and would silently
      // build a request with a missing tax rate otherwise.
      talker.error('getByTaxType($taxtype) failed: $e\n$st');
      rethrow;
    }
  }

  @override
  Future<ITransaction?> manageTransaction({
    required String transactionType,
    required bool isExpense,
    required String branchId,
    String? shiftId,
    String status = PENDING,
    bool includeSubTotalCheck = false,
  }) async {
    // Pending POS carts must be unique per device/agent scope. Serialize find-
    // or-create with [_ensureNextPendingCartIfNeeded] so Send-for-Review /
    // stream-empty handlers cannot mint two pending ids in a race.
    if (status == PENDING) {
      final lock = _lockForPendingCartScope(
        branchId,
        transactionType,
        isExpense,
      );
      return lock.synchronized(
        () => _findOrCreateTransactionUnlocked(
          transactionType: transactionType,
          isExpense: isExpense,
          branchId: branchId,
          shiftId: shiftId,
          status: status,
          includeSubTotalCheck: includeSubTotalCheck,
        ),
      );
    }
    return _findOrCreateTransactionUnlocked(
      transactionType: transactionType,
      isExpense: isExpense,
      branchId: branchId,
      shiftId: shiftId,
      status: status,
      includeSubTotalCheck: includeSubTotalCheck,
    );
  }

  /// Find-or-create implementation. For [PENDING], callers that already hold
  /// [_lockForPendingCartScope] must call this directly; everyone else goes
  /// through [manageTransaction].
  Future<ITransaction?> _findOrCreateTransactionUnlocked({
    required String transactionType,
    required bool isExpense,
    required String branchId,
    String? shiftId,
    String status = PENDING,
    bool includeSubTotalCheck = false,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) return null;

      final saleDeviceId = await resolveSaleDeviceId();

      // 1. Check for existing transaction
      final agentId = ProxyService.box.getUserId();
      final Map<String, dynamic> args = {
        'branchId': branchId,
        'status': status,
        'transactionType': transactionType,
        'isExpense': isExpense,
        'deviceId': saleDeviceId,
      };

      String query =
          "SELECT * FROM transactions WHERE branchId = :branchId AND status = :status AND transactionType = :transactionType AND isExpense = :isExpense AND deviceId = :deviceId";
      if (agentId != null) {
        query += " AND agentId = :agentId";
        args['agentId'] = agentId;
      }

      query += " ORDER BY createdAt DESC";

      final result = await ditto.store.execute(query, arguments: args);

      if (result.items.isNotEmpty) {
        final data = Map<String, dynamic>.from(result.items.first.value);
        final txn = _convertFromDittoDocument(data);
        // Robustness: ensure we don't accidentally return a completed transaction
        if (txn.status == status) {
          return txn;
        }
      }

      // 2. Create new transaction if none exists
      final now = DateTime.now().toUtc();
      // Per-branch, best-effort sequential ticket reference (starts at 1) —
      // distinct from this transaction's Ditto id. See [nextTicketReferenceNumber].
      final ticketReference = (await nextTicketReferenceNumber(
        ditto: ditto,
        branchId: branchId,
      )).toString();

      final newTransaction = ITransaction(
        agentId: agentId ?? 'unknown',
        deviceId: saleDeviceId,
        lastTouched: now,
        reference: ticketReference,
        transactionNumber: ticketReference,
        status: status,
        isExpense: isExpense,
        isIncome: !isExpense,
        transactionType: transactionType,
        subTotal: 0.0,
        cashReceived: 0.0,
        updatedAt: now,
        customerChangeDue: 0.0,
        paymentType: ProxyService.box.paymentType() ?? "Cash",
        branchId: branchId,
        createdAt: now,
        shiftId: shiftId,
        // Normal Sale unless the operator turned on Proforma/Training mode.
        // This used to hardcode "TS" for sales, which tagged every sale as a
        // training receipt and blocked sharing/printing it. Proforma/Training
        // are *sale* modes, so an expense stays NS either way.
        receiptType: isExpense
            ? TransactionReceptType.NS
            : defaultSaleReceiptType(),
      );

      await ditto.store.execute(
        "INSERT INTO transactions DOCUMENTS (:doc)",
        arguments: {'doc': _transactionToMap(newTransaction)},
      );

      // Do NOT background-sync manageTransaction here. cloudSync's
      // manageTransaction mints a *new* Brick UUID when it does not see the
      // Capella/Ditto pending row yet; that second PENDING can sync back into
      // Ditto and flip the checkout Txn ID (1 → 2) after Send-for-Review / Pay.
      // Capella is the sole writer for POS pending carts.

      return newTransaction;
    } catch (e, s) {
      talker.error('Error in manageTransaction: $e', s);
      return null;
    }
  }

  @override
  Stream<ITransaction> manageTransactionStream({
    required String transactionType,
    required bool isExpense,
    required String branchId,
    bool includeSubTotalCheck = false,
  }) async* {
    talker.info('Managing transaction stream for branch: $branchId');

    await resolveSaleDeviceId();

    // 1. Try to find an existing pending transaction
    Stream<ITransaction> pendingStream = pendingTransaction(
      branchId: branchId,
      transactionType: transactionType,
      isExpense: isExpense,
    );

    // Wait for the first event to see if we have a transaction
    ITransaction? existingTransaction;
    try {
      existingTransaction = await pendingStream.first.timeout(
        const Duration(milliseconds: 800),
      );
    } catch (e) {
      // Timeout means no pending transaction found quickly
    }

    if (existingTransaction != null && existingTransaction.status == PENDING) {
      yield existingTransaction;
      yield* pendingStream.where((txn) => txn.status == PENDING);
    } else {
      // 2. If no pending transaction, create one
      ITransaction? newTransaction = await manageTransaction(
        transactionType: transactionType,
        isExpense: isExpense,
        branchId: branchId,
        status: PENDING,
        includeSubTotalCheck: includeSubTotalCheck,
      );

      if (newTransaction != null) {
        yield newTransaction;
        // Continue listening to updates
        yield* pendingTransaction(
          branchId: branchId,
          transactionType: transactionType,
          isExpense: isExpense,
        ).where((txn) => txn.status == PENDING);
      }
    }
  }

  FutureOr<void> assignCustomerToTransaction({
    required Customer customer,
    required ITransaction transaction,
    bool includeTin = true,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for assignCustomerToTransaction');
      throw StateError('Ditto not initialized for assignCustomerToTransaction');
    }

    // Keep the in-memory model in sync for callers that read it after await.
    transaction.customerId = customer.id;
    transaction.customerName = customer.custNm;
    transaction.customerPhone = customer.telNo;
    transaction.currentSaleCustomerPhoneNumber = customer.telNo;
    // customerTin is set in setTinOrClear below (including NULL clears),
    // unless [includeTin] is false: the sale keeps the TIN it was signed with.

    final now = DateTime.now();
    final arguments = <String, dynamic>{
      'id': transaction.id,
      'updatedAt': now.toIso8601String(),
      'lastTouched': now.toIso8601String(),
    };
    final updates = <String>[
      'updatedAt = :updatedAt',
      'lastTouched = :lastTouched',
    ];

    // Non-null fields keep prior write semantics. TIN must also clear when the
    // customer no longer has one — otherwise parked/pending sales keep a stale
    // customerTin and still demand a purchase code at pay time.
    void setIfPresent(String field, dynamic value) {
      if (value != null) {
        updates.add('$field = :$field');
        arguments[field] = value;
      }
    }

    void setTinOrClear(String? tin) {
      final trimmed = tin?.trim() ?? '';
      if (trimmed.isEmpty) {
        updates.add('customerTin = NULL');
        transaction.customerTin = null;
      } else {
        updates.add('customerTin = :customerTin');
        arguments['customerTin'] = trimmed;
        transaction.customerTin = trimmed;
      }
    }

    setIfPresent('customerId', customer.id);
    setIfPresent('customerName', customer.custNm);
    if (includeTin) setTinOrClear(customer.custTin);
    setIfPresent('customerPhone', customer.telNo);
    setIfPresent('currentSaleCustomerPhoneNumber', customer.telNo);

    // Match other Capella transaction updates: both `_id` and `id`. Some rows
    // only resolve on one side depending on how they were inserted/synced.
    final query =
        'UPDATE transactions SET ${updates.join(', ')} '
        'WHERE _id = :id OR id = :id';

    await ditto.store.execute(query, arguments: arguments);
    talker.info(
      'Assigned customer ${customer.id} to transaction ${transaction.id} (Capella)',
    );
  }

  @override
  FutureOr<void> removeCustomerFromTransaction({
    required ITransaction transaction,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for removeCustomerFromTransaction');
      throw StateError(
        'Ditto not initialized for removeCustomerFromTransaction',
      );
    }

    final targetId = transaction.id;
    final now = DateTime.now();

    transaction.customerId = null;
    transaction.customerName = null;
    transaction.customerTin = null;
    transaction.customerPhone = null;
    transaction.currentSaleCustomerPhoneNumber = null;

    final query =
        'UPDATE transactions SET '
        'customerId = NULL, '
        'customerName = NULL, '
        'customerTin = NULL, '
        'customerPhone = NULL, '
        'currentSaleCustomerPhoneNumber = NULL, '
        'updatedAt = :updatedAt, '
        'lastTouched = :lastTouched '
        'WHERE _id = :id OR id = :id';

    await ditto.store.execute(
      query,
      arguments: {
        'id': targetId,
        'updatedAt': now.toIso8601String(),
        'lastTouched': now.toIso8601String(),
      },
    );
    talker.info('Removed customer from transaction $targetId (Capella)');
  }

  @override
  Future<ITransaction> assignTransaction({
    required Variant variant,
    required ITransaction pendingTransaction,
    Purchase? purchase,
    double? updatableQty,
    int? invoiceNumber,
    required bool doneWithTransaction,
    required Business business,
    required int randomNumber,
    required String sarTyCd,

    /// usualy the flag useTransactionItemForQty is needed when we are dealing with adjustment
    /// transaction i.e not original transaction
    bool useTransactionItemForQty = false,
    TransactionItem? item,
  }) {
    throw UnimplementedError(
      'assignTransaction needs to be implemented for Capella',
    );
  }

  @override
  Future<bool> saveTransactionItem({
    double? compositePrice,
    bool? ignoreForReport,
    double? updatableQty,
    required Variant variation,
    required bool doneWithTransaction,
    required double amountTotal,
    required bool customItem,
    required ITransaction pendingTransaction,
    int? invoiceNumber,
    required double currentStock,
    bool useTransactionItemForQty = false,
    required bool partOfComposite,
    TransactionItem? item,
    String? sarTyCd,
    bool updatePendingTransactionSubtotal = true,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for saveTransactionItem');
        return false;
      }

      // 1. Does this cart already have a line for this variant?
      //
      // Asked per tap this cost 2-4.6s on a 60-line cart — longer than reading
      // the whole collection — because every cart write, the observer replaying
      // all N rows after it, and replication were all queued on the same store.
      // The cart's own lines are ours: seed once, then answer from memory.
      final lookupSw = Stopwatch()..start();
      if (!cartLineDocCache.isSeeded(pendingTransaction.id)) {
        final seed = await ditto.store.execute(
          'SELECT _id, id, qty, variantId, remainingStock, supplyPriceAtSale, '
          'supplyPrice, dcRt, taxTyCd, taxPercentage '
          'FROM transaction_items WHERE transactionId = :transactionId',
          arguments: {'transactionId': pendingTransaction.id},
        );
        cartLineDocCache.seed(
          transactionId: pendingTransaction.id,
          rows: seed.items.map((d) => Map<String, dynamic>.from(d.value)),
        );
      }
      var existingLine = cartLineDocCache.lineFor(
        transactionId: pendingTransaction.id,
        variantId: variation.id,
      );
      // A miss is not proof the line is absent. The cart's own observer also
      // seeds this cache (`transactionItemsStreams`), and that query is
      // *filtered* — active, doneWithTransaction and branchId — so a line the
      // filter excludes is dropped from a cache that claims to be complete. A
      // line another device just added to the same cart is missing for the same
      // reason. Inserting on a false miss writes a second row for the variant.
      // One indexed read, only when the variant is not cached — never on the
      // repeat tap this cache exists for. Unfiltered, to match the seed above.
      if (existingLine == null) {
        final confirm = await ditto.store.execute(
          'SELECT _id, id, qty, variantId, remainingStock, supplyPriceAtSale, '
          'supplyPrice, dcRt, taxTyCd, taxPercentage '
          'FROM transaction_items '
          'WHERE transactionId = :transactionId AND variantId = :variantId '
          'LIMIT 1',
          arguments: {
            'transactionId': pendingTransaction.id,
            'variantId': variation.id,
          },
        );
        if (confirm.items.isNotEmpty) {
          existingLine = Map<String, dynamic>.from(confirm.items.first.value);
          talker.warning(
            'cartLineDocCache miss for variant ${variation.id} on cart '
            '${pendingTransaction.id} was wrong — the store has the line; '
            'updating it instead of inserting a duplicate.',
          );
          cartLineDocCache.record(
            transactionId: pendingTransaction.id,
            variantId: variation.id,
            row: existingLine,
          );
        }
      }
      final lookupMs = lookupSw.elapsedMilliseconds;
      var seqMs = 0;
      var upsertMs = 0;

      // Optimize SubTotal calculation by avoiding full re-fetch of items
      double delta = 0.0;

      if (existingLine != null) {
        // Update existing item
        final existingItemData = Map<String, dynamic>.from(existingLine);
        final double currentQty = (existingItemData['qty'] as num).toDouble();
        final double newQty = updatableQty ?? (currentQty + 1);
        final double qtyDelta = newQty - currentQty;
        final prevRem = (existingItemData['remainingStock'] as num?)
            ?.toDouble();
        final double newRemainingStock = prevRem != null
            ? prevRem - qtyDelta
            : currentStock - newQty;

        final unitSupply =
            (existingItemData['supplyPriceAtSale'] as num?)?.toDouble() ??
            (existingItemData['supplyPrice'] as num?)?.toDouble() ??
            variation.supplyPrice ??
            0;
        final newSplyAmt = unitSupply * newQty;

        final lineDcRt =
            (existingItemData['dcRt'] as num?)?.toDouble() ??
            variation.dcRt ??
            0.0;
        final taxTyCd =
            existingItemData['taxTyCd']?.toString() ?? variation.taxTyCd;
        final taxPct =
            (existingItemData['taxPercentage'] as num?)?.toDouble() ??
            variation.taxPercentage ??
            18.0;
        final oldPricing = SaleLinePricing.compute(
          unitPrice: amountTotal,
          qty: currentQty,
          dcRt: lineDcRt.toDouble(),
          taxTyCd: taxTyCd,
          taxPercentage: taxPct.toDouble(),
        );
        final newPricing = SaleLinePricing.compute(
          unitPrice: amountTotal,
          qty: newQty,
          dcRt: lineDcRt.toDouble(),
          taxTyCd: taxTyCd,
          taxPercentage: taxPct.toDouble(),
        );

        final upsertSw = Stopwatch()..start();
        await ditto.store.execute(
          "UPDATE transaction_items SET qty = :qty, totAmt = :totAmt, remainingStock = :remainingStock, splyAmt = :splyAmt, supplyPriceAtSale = :supplyPriceAtSale, supplyPrice = :supplyPrice, dcRt = :dcRt, dcAmt = :dcAmt, discount = :discount, taxblAmt = :taxblAmt, taxAmt = :taxAmt, updatedAt = :updatedAt WHERE _id = :id",
          arguments: {
            'qty': newQty,
            'totAmt': newPricing.totAmt,
            'remainingStock': newRemainingStock,
            'splyAmt': newSplyAmt,
            'supplyPriceAtSale': unitSupply,
            'supplyPrice': unitSupply,
            'dcRt': newPricing.dcRt,
            'dcAmt': newPricing.dcAmt,
            'discount': newPricing.discount,
            'taxblAmt': newPricing.taxblAmt,
            'taxAmt': newPricing.taxAmt,
            'updatedAt': DateTime.now().toIso8601String(),
            'id': _dittoDocumentId(existingItemData),
          },
        );

        upsertMs = upsertSw.elapsedMilliseconds;
        cartLineDocCache.record(
          transactionId: pendingTransaction.id,
          variantId: variation.id,
          row: {
            ...existingItemData,
            'qty': newQty,
            'remainingStock': newRemainingStock,
            'supplyPriceAtSale': unitSupply,
            'supplyPrice': unitSupply,
            'dcRt': newPricing.dcRt,
          },
        );

        delta = newPricing.subtotalNet - oldPricing.subtotalNet;
      } else {
        // Insert new item — assign per-transaction line seq (legacy Brick parity).
        // Do not copy [variation.itemSeq] (catalog field); it breaks cart/export order.
        // Hand out the next seq from an in-memory high-water mark rather than
        // asking the store on every insert. Asking cost O(lines) per insert —
        // O(n^2) to build a cart — whether it selected every row (materialising
        // 59 documents to add the 60th line) or made the store find the max.
        // Seeding is one query per cart, on the first insert, which for a fresh
        // cart reads nothing: a whole cart is now O(n).
        //
        // ORDER BY is fine in a store query — Ditto 5 only rejects it in *sync
        // subscriptions* (see transaction_item_mixin.dart:126 for the shape).
        final seqSw = Stopwatch()..start();
        int? nextItemSeq = _cartLineSeqCache.nextFor(pendingTransaction.id);
        if (nextItemSeq == null) {
          final seqResult = await ditto.store.execute(
            'SELECT itemSeq FROM transaction_items WHERE transactionId = :transactionId '
            'ORDER BY itemSeq DESC LIMIT 1',
            arguments: {'transactionId': pendingTransaction.id},
          );
          final maxSeq = seqResult.items.isEmpty
              ? 0
              : ((seqResult.items.first.value['itemSeq'] as num?)?.toInt() ??
                    0);
          nextItemSeq = maxSeq + 1;
        }
        seqMs = seqSw.elapsedMilliseconds;
        _cartLineSeqCache.record(
          transactionId: pendingTransaction.id,
          seq: nextItemSeq,
        );

        final double qty = updatableQty ?? 1.0;
        final unitSupply = variation.supplyPrice ?? 0;
        final lineSupplyAmt = unitSupply * qty;
        final pricing = SaleLinePricing.compute(
          unitPrice: amountTotal,
          qty: qty,
          dcRt: variation.dcRt?.toDouble(),
          taxTyCd: variation.taxTyCd,
          taxPercentage: (variation.taxPercentage ?? 18.0).toDouble(),
        );

        final newItem = TransactionItem(
          name: variation.name,
          transactionId: pendingTransaction.id,
          variantId: variation.id,
          qty: qty,
          remainingStock: currentStock - qty,
          price: amountTotal, // Unit price
          totAmt: pricing.totAmt,
          discount: pricing.discount,
          dcRt: pricing.dcRt,
          dcAmt: pricing.dcAmt,
          taxblAmt: pricing.taxblAmt,
          taxAmt: pricing.taxAmt,
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
          isRefunded: false,
          doneWithTransaction: doneWithTransaction,
          active: true,
          branchId: pendingTransaction.branchId!,
          prc: variation.retailPrice ?? 0.0,
          ttCatCd: variation.ttCatCd,
          itemSeq: nextItemSeq,
          isrccCd: variation.isrccCd,
          isrccNm: variation.isrccNm,
          isrcRt: variation.isrcRt,
          isrcAmt: variation.isrcAmt,
          taxTyCd: variation.taxTyCd,
          bcd: variation.bcd,
          sku: variation.sku,
          taxPercentage: variation.taxPercentage,
          supplyPrice: variation.supplyPrice,
          supplyPriceAtSale: variation.supplyPrice,
          itemClsCd: variation.itemClsCd,
          itemTyCd: variation.itemTyCd,
          itemStdNm: variation.itemStdNm,
          orgnNatCd: variation.orgnNatCd,
          pkg: variation.pkg,
          itemCd: variation.itemCd,
          pkgUnitCd: variation.pkgUnitCd,
          qtyUnitCd: variation.qtyUnitCd,
          itemNm: variation.itemNm,
          splyAmt: lineSupplyAmt,
          tin: variation.tin,
          bhfId: variation.bhfId,
          dftPrc: variation.dftPrc,
          addInfo: variation.addInfo,
          isrcAplcbYn: variation.isrcAplcbYn,
          useYn: variation.useYn,
          regrId: variation.regrId,
          regrNm: variation.regrNm,
          modrId: variation.modrId,
          modrNm: variation.modrNm,
        );

        final docMap = await TransactionItemDittoAdapter.instance
            .toDittoDocument(newItem);

        final insertSw = Stopwatch()..start();
        await ditto.store.execute(
          "INSERT INTO transaction_items DOCUMENTS (:doc)",
          arguments: {'doc': docMap},
        );
        upsertMs = insertSw.elapsedMilliseconds;
        cartLineDocCache.record(
          transactionId: pendingTransaction.id,
          variantId: variation.id,
          row: {
            '_id': docMap['_id'],
            'id': newItem.id,
            'variantId': variation.id,
            'qty': qty,
            'remainingStock': newItem.remainingStock,
            'supplyPriceAtSale': unitSupply,
            'supplyPrice': unitSupply,
            'dcRt': pricing.dcRt,
            'taxTyCd': variation.taxTyCd,
            'taxPercentage': variation.taxPercentage,
          },
        );
        // Ensure we pass the created item to background sync to prevent duplicates
        item = newItem;

        delta = pricing.subtotalNet;
      }

      var subtotalMs = 0;
      if (updatePendingTransactionSubtotal && delta != 0) {
        final subtotalSw = Stopwatch()..start();
        _scheduleSubtotalDelta(
          transactionId: pendingTransaction.id,
          delta: delta,
        );
        subtotalMs = subtotalSw.elapsedMilliseconds;
      }

      // Which store call a slow cart write spent its time in. The subtotal
      // bump writes the *transactions* document, which every branch-wide
      // `SELECT * FROM transactions` observer wakes on; the item calls do not.
      // Separating them says whether a stalled cart is the line write or the
      // parent-row write it triggers.
      unawaited(_logLocalStoreScanCostOnce());

      final storeTotalMs = lookupMs + seqMs + upsertMs + subtotalMs;
      final storeBreakdown =
          '[cart_write_store] lookup_ms=$lookupMs seq_ms=$seqMs '
          'upsert_ms=$upsertMs subtotal_ms=$subtotalMs '
          'mode=${existingLine != null ? 'update' : 'insert'} '
          'total_ms=$storeTotalMs';
      if (storeTotalMs >= 1000) {
        talker.warning(storeBreakdown);
      } else {
        talker.debug(storeBreakdown);
      }

      return true;
    } catch (e, s) {
      talker.error('Error saving transaction item to Capella: $e', s);
      return false;
    }
  }

  @override
  Future<void> markItemAsDoneWithTransaction({
    required List<TransactionItem> inactiveItems,
    required ITransaction pendingTransaction,
    required bool ignoreForReport,
    bool isDoneWithTransaction = false,
  }) async {
    if (inactiveItems.isEmpty) return;
    for (final inactiveItem in inactiveItems) {
      inactiveItem.active = true;
      if (isDoneWithTransaction) {
        await updateTransactionItem(
          transactionItemId: inactiveItem.id,
          ignoreForReport: ignoreForReport,
          doneWithTransaction: true,
        );
      }
    }
  }

  Future<void> updateTransactionItem({
    double? qty,
    required String transactionItemId,
    double? discount,
    bool? active,
    double? taxAmt,
    int? quantityApproved,
    int? quantityRequested,
    bool? ebmSynced,
    bool? isRefunded,
    bool? incrementQty,
    double? price,
    double? prc,
    bool? doneWithTransaction,
    int? quantityShipped,
    double? taxblAmt,
    double? totAmt,
    double? dcRt,
    double? dcAmt,
    double? splyAmt, // Added missing parameter
    required bool ignoreForReport,
    bool skipParentSaleSubtotalRecalc = false,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for updateTransactionItem');
        return;
      }

      final itemRow = await ditto.store.execute(
        "SELECT * FROM transaction_items WHERE _id = :id OR id = :id",
        arguments: {'id': transactionItemId},
      );
      if (itemRow.items.isEmpty) return;

      final d = Map<String, dynamic>.from(itemRow.items.first.value);

      // This writes a line behind the add path's cache; leaving the cached copy
      // in place would let the next tap compute a qty from a stale row.
      cartLineDocCache.forget(d['transactionId']?.toString() ?? '');

      final double oldQtyFromDb = (d['qty'] as num).toDouble();
      // incrementQty with null qty means +1 (see TransactionItemTable / brick mixin).
      final double? resolvedNewQty = incrementQty == true
          ? oldQtyFromDb + (qty ?? 1)
          : qty;

      final Map<String, dynamic> arguments = {'id': transactionItemId};
      final List<String> updates = [];

      void addUpdate(String field, dynamic value) {
        if (value != null) {
          updates.add('$field = :$field');
          arguments[field] = value;
        }
      }

      if (resolvedNewQty != null) {
        final newQty = resolvedNewQty;
        final qtyDelta = newQty - oldQtyFromDb;
        if (qtyDelta != 0) {
          final oldRem = (d['remainingStock'] as num?)?.toDouble();
          double? newRem;
          if (oldRem != null) {
            newRem = oldRem - qtyDelta;
            addUpdate('remainingStock', newRem);
          }
          // When remainingStock was never set on the row, skip Ditto reads here —
          // POS +/- taps should stay instant (was: blocking `getVariant`).
        }
      }

      // Cart-touch fields bump updatedAt (POS order). Checkout flags must not —
      // otherwise every line gets the same “done” timestamp and export order
      // diverges from QuickSellingView (which sorted by pre-checkout updatedAt).
      final touchesCartOrder =
          resolvedNewQty != null ||
          price != null ||
          prc != null ||
          discount != null ||
          taxAmt != null ||
          taxblAmt != null ||
          totAmt != null ||
          dcRt != null ||
          dcAmt != null ||
          splyAmt != null ||
          incrementQty == true;

      addUpdate('qty', resolvedNewQty);
      addUpdate('price', price);
      addUpdate('prc', prc); // Often same as price
      addUpdate('active', active);
      addUpdate('isRefunded', isRefunded);
      addUpdate('doneWithTransaction', doneWithTransaction);
      addUpdate('ebmSynced', ebmSynced);
      addUpdate('quantityShipped', quantityShipped);
      addUpdate('ignoreForReport', ignoreForReport);
      addUpdate('discount', discount);
      addUpdate('taxAmt', taxAmt);
      addUpdate('quantityApproved', quantityApproved);
      addUpdate('quantityRequested', quantityRequested);
      addUpdate('taxblAmt', taxblAmt);
      if (totAmt != null) {
        addUpdate('totAmt', totAmt);
      } else if (resolvedNewQty != null && price == null && prc == null) {
        final unitPriceRow = (d['price'] as num?)?.toDouble() ?? 0.0;
        // POS qty +/- only passes qty — recompute tax/discount line fields so
        // RRA/signing stay aligned with SaleLinePricing (add-to-cart path).
        if (taxAmt == null && taxblAmt == null && dcAmt == null) {
          final pricing = SaleLinePricing.compute(
            unitPrice: unitPriceRow,
            qty: resolvedNewQty,
            dcRt: dcRt ?? (d['dcRt'] as num?)?.toDouble() ?? 0.0,
            taxTyCd: d['taxTyCd']?.toString() ?? 'B',
            taxPercentage: (d['taxPercentage'] as num?)?.toDouble() ?? 18.0,
          );
          addUpdate('totAmt', pricing.totAmt);
          addUpdate('taxAmt', pricing.taxAmt);
          addUpdate('taxblAmt', pricing.taxblAmt);
          addUpdate('dcAmt', pricing.dcAmt);
          addUpdate('discount', pricing.discount);
          addUpdate('dcRt', pricing.dcRt);
        } else {
          addUpdate('totAmt', unitPriceRow * resolvedNewQty);
        }
      } else if ((dcRt != null || dcAmt != null) &&
          taxAmt == null &&
          taxblAmt == null) {
        // Cart % discount path: recompute line tax/totals from discount fields.
        final unitPriceRow = (d['price'] as num?)?.toDouble() ?? 0.0;
        final pricing = SaleLinePricing.compute(
          unitPrice: unitPriceRow,
          qty: oldQtyFromDb,
          dcRt: dcRt ?? (d['dcRt'] as num?)?.toDouble() ?? 0.0,
          taxTyCd: d['taxTyCd']?.toString() ?? 'B',
          taxPercentage: (d['taxPercentage'] as num?)?.toDouble() ?? 18.0,
        );
        addUpdate('totAmt', pricing.totAmt);
        addUpdate('taxAmt', pricing.taxAmt);
        addUpdate('taxblAmt', pricing.taxblAmt);
        if (dcAmt == null) addUpdate('dcAmt', pricing.dcAmt);
        if (discount == null) addUpdate('discount', pricing.discount);
        if (dcRt == null) addUpdate('dcRt', pricing.dcRt);
      }
      addUpdate('dcRt', dcRt);
      addUpdate('dcAmt', dcAmt);
      if (touchesCartOrder) {
        addUpdate('updatedAt', DateTime.now().toIso8601String());
      }

      // Unit snapshot: supplyPriceAtSale (and supplyPrice) = cost per unit at sale.
      // Line COGS splyAmt = unit × qty so when qty==1, splyAmt equals supplyPriceAtSale.
      double? resolvedSplyAmt = splyAmt;
      double? unitSupplySynced;
      if (resolvedSplyAmt == null && resolvedNewQty != null) {
        final rawSup = d['supplyPriceAtSale'] ?? d['supplyPrice'];
        double unitSupply;
        if (rawSup != null) {
          unitSupply = (rawSup as num).toDouble();
        } else {
          final existingSply = (d['splyAmt'] as num?)?.toDouble();
          if (existingSply != null && oldQtyFromDb.abs() > 1e-9) {
            unitSupply = existingSply / oldQtyFromDb;
          } else {
            unitSupply = 0;
          }
        }
        unitSupplySynced = unitSupply;
        resolvedSplyAmt = unitSupply * resolvedNewQty;
      }
      addUpdate('splyAmt', resolvedSplyAmt);
      if (unitSupplySynced != null) {
        addUpdate('supplyPriceAtSale', unitSupplySynced);
        addUpdate('supplyPrice', unitSupplySynced);
      }

      if (updates.isEmpty) return;

      final query =
          'UPDATE transaction_items SET ${updates.join(', ')} WHERE _id = :id OR id = :id';

      await ditto.store.execute(query, arguments: arguments);

      if (skipParentSaleSubtotalRecalc) {
        return;
      }

      final String? transactionId = d['transactionId'];
      final bool onlyQtyChangesLineTotals =
          resolvedNewQty != null &&
          price == null &&
          prc == null &&
          discount == null &&
          dcRt == null &&
          dcAmt == null &&
          taxAmt == null &&
          taxblAmt == null &&
          totAmt == null &&
          active == null &&
          splyAmt == null;

      if (transactionId != null && onlyQtyChangesLineTotals) {
        final unitPriceRow = (d['price'] as num?)?.toDouble() ?? 0.0;
        final qtyDelta = resolvedNewQty - oldQtyFromDb;
        await _bumpTransactionSubtotalFromQtyDelta(
          transactionId: transactionId,
          unitPrice: unitPriceRow,
          qtyDelta: qtyDelta,
        );
      } else {
        final bool affectsLineTotals =
            resolvedNewQty != null ||
            price != null ||
            prc != null ||
            discount != null ||
            dcRt != null ||
            dcAmt != null ||
            taxAmt != null ||
            taxblAmt != null ||
            totAmt != null ||
            active != null ||
            splyAmt != null;
        if (transactionId != null && affectsLineTotals) {
          await _recalculateTransactionSubTotal(transactionId);
        }
      }
    } catch (e, s) {
      talker.error('Error in updateTransactionItem: $e', s);
    }
  }

  /// Adjust transaction subtotal (Ditto forbids `field + :param` style updates for
  /// register fields — use read + scalar SET instead).
  /// Adjust transaction subtotal in Ditto (read + scalar SET). Public so
  /// [CapellaTransactionItemMixin] can bump subtotal after inserting a line.
  /// Whether the one-shot local-store probe has already run this session.
  static bool _loggedLocalStoreScanCost = false;

  /// Reports how much of the local store a cart write's queries have to walk.
  ///
  /// A cart write's SELECTs took seconds while its INSERT took 15ms, because
  /// the fields they filter on were unindexed and every `WHERE transactionId =
  /// …` was a full scan (see `local_store_indexes.dart`). Keep the probe: it is
  /// how we tell an index is doing its job, and it still separates size from
  /// congestion if a query goes slow again.
  ///
  /// Runs once per session, unawaited, after a write has already completed.
  Future<void> _logLocalStoreScanCostOnce() async {
    if (_loggedLocalStoreScanCost) return;
    _loggedLocalStoreScanCost = true;
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) return;

      // Idempotent: covers any init path that does not run through
      // setupDittoWithSync, and says on the log whether the indexes are there.
      await ensureLocalStoreIndexes(ditto: ditto);

      final itemsSw = Stopwatch()..start();
      final items = await ditto.store.execute(
        'SELECT _id FROM transaction_items',
      );
      final itemsMs = itemsSw.elapsedMilliseconds;

      final txnsSw = Stopwatch()..start();
      final txns = await ditto.store.execute('SELECT _id FROM transactions');
      final txnsMs = txnsSw.elapsedMilliseconds;

      talker.warning(
        '[local_store_scan] transaction_items=${items.items.length} rows '
        'in ${itemsMs}ms; transactions=${txns.items.length} rows '
        'in ${txnsMs}ms',
      );
    } catch (e) {
      talker.warning('[local_store_scan] probe failed: $e');
    }
  }

  /// Cart subtotal deltas not yet written to the parent transaction document.
  static final PendingSubtotalDeltas _pendingSubtotalDeltas =
      PendingSubtotalDeltas();

  /// Defers the parent-row subtotal write until a burst of taps stops.
  ///
  /// See [PendingSubtotalDeltas] for why the per-line write is not needed and
  /// what must discard a gathered delta.
  void _scheduleSubtotalDelta({
    required String transactionId,
    required double delta,
  }) {
    _pendingSubtotalDeltas.add(
      transactionId: transactionId,
      delta: delta,
      onFlush: (id, summed) => dittoAdjustTransactionSubtotalByDelta(
        transactionId: id,
        delta: summed,
      ),
    );
  }

  /// Writes the gathered delta for [transactionId] now, if any is owed.
  Future<void> flushPendingSubtotalDelta({required String transactionId}) {
    return _pendingSubtotalDeltas.flush(
      transactionId: transactionId,
      onFlush: (id, summed) => dittoAdjustTransactionSubtotalByDelta(
        transactionId: id,
        delta: summed,
      ),
    );
  }

  /// Drops the gathered delta for [transactionId] without writing it.
  static void _discardPendingSubtotalDelta(String transactionId) =>
      _pendingSubtotalDeltas.discard(transactionId);

  Future<void> dittoAdjustTransactionSubtotalByDelta({
    required String transactionId,
    required double delta,
  }) async {
    if (delta == 0) return;

    final ditto = dittoService.dittoInstance;
    if (ditto == null) return;

    final tid = transactionId;
    final row = await ditto.store.execute(
      'SELECT subTotal FROM transactions WHERE _id = :tid OR id = :tid LIMIT 1',
      arguments: {'tid': tid},
    );
    if (row.items.isEmpty) return;

    final current =
        (Map<String, dynamic>.from(row.items.first.value)['subTotal'] as num?)
            ?.toDouble() ??
        0.0;
    final newSubTotal = current + delta;

    final now = DateTime.now().toIso8601String();
    await ditto.store.execute(
      'UPDATE transactions SET subTotal = :subTotal, updatedAt = :ua, lastTouched = :lt WHERE _id = :tid OR id = :tid',
      arguments: {'subTotal': newSubTotal, 'ua': now, 'lt': now, 'tid': tid},
    );
  }

  /// Fast path for POS qty +/- : one SELECT + scalar UPDATE (Ditto-safe subtotal bump).
  Future<void> _bumpTransactionSubtotalFromQtyDelta({
    required String transactionId,
    required double unitPrice,
    required double qtyDelta,
  }) async {
    _scheduleSubtotalDelta(
      transactionId: transactionId,
      delta: unitPrice * qtyDelta,
    );
  }

  Future<void> _recalculateTransactionSubTotal(String transactionId) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return;

    final itemsResult = await ditto.store.execute(
      "SELECT * FROM transaction_items WHERE transactionId = :tid AND active = :active",
      arguments: {'tid': transactionId, 'active': true},
    );

    double newSubTotal = 0.0;
    for (final item in itemsResult.items) {
      final data = Map<String, dynamic>.from(item.value);
      final qty = (data['qty'] as num?)?.toDouble() ?? 0.0;
      final price = (data['price'] as num?)?.toDouble() ?? 0.0;
      newSubTotal += price * qty;
    }

    await updateTransaction(
      transactionId: transactionId,
      subTotal: newSubTotal,
      updatedAt: DateTime.now(),
      lastTouched: DateTime.now(),
    );
  }

  /// Updates a transaction with the provided details.
  ///
  /// The [transaction] parameter is required and represents the transaction to update.
  /// The [isUnclassfied] parameter is used to mark the transaction as unclassified,
  /// meaning it is neither income nor expense. This helps avoid incorrect computations
  /// on the dashboard.
  @override
  Future<void> updateTransaction({
    ITransaction? transaction,
    String? receiptType,
    double? subTotal,
    String? note,
    String? status,
    String? customerId,
    bool? ebmSynced,
    String? sarTyCd,
    String? reference,
    String? customerTin,
    String? customerBhfId,
    double? cashReceived,
    bool? isRefunded,
    double? refundedAmount,
    String? refundReason,
    String? refundMethod,
    String? customerName,
    String? ticketName,
    DateTime? updatedAt,
    int? invoiceNumber,
    DateTime? lastTouched,
    int? supplierId,
    int? receiptNumber,
    int? totalReceiptNumber,
    bool? isProformaMode,
    String? sarNo,
    String? orgSarNo,
    bool? receiptPrinted,
    String? cashierName,
    bool isUnclassfied = false,
    bool? isTrainingMode,
    String? transactionId,
    String? customerPhone,
    String? customerType,
    bool? isLoan,
    double? remainingBalance,
    bool skipDittoSync = false,
    bool deferEnsureNextPendingCart = false,
    String? reviewedBy,
    DateTime? reviewedAt,
    String? handoverBy,
    DateTime? handoverAt,
    String? requireCurrentStatus,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for updateTransaction');
      return;
    }

    final targetId = transaction?.id ?? transactionId;
    if (targetId == null) {
      talker.error('No transaction ID provided for update');
      return;
    }

    final Map<String, dynamic> arguments = {'id': targetId};
    final List<String> updates = [];

    void addUpdate(String field, dynamic value) {
      if (value != null) {
        updates.add('$field = :$field');
        if (value is DateTime) {
          arguments[field] = value.toIso8601String();
        } else {
          arguments[field] = value;
        }
      }
    }

    void addFieldUpdate(String field, dynamic value) {
      updates.add('$field = :$field');
      if (value is DateTime) {
        arguments[field] = value.toIso8601String();
      } else {
        arguments[field] = value;
      }
    }

    // Only persist status when the caller passes [status] explicitly. Using
    // `transaction?.status` here caused regressions: a stale in-memory
    // [ITransaction] (e.g. from a provider or an unawaited callback) could
    // still be PENDING after Ditto was already updated to COMPLETE, and a
    // later partial update (customer fields, receipt counters, subtotal, …)
    // would overwrite the row back to PENDING without any exception (so
    // rollback in previewCart never runs). Callers that intend to set status
    // from a model should pass `status: transaction.status`.
    if (status != null) {
      addUpdate('status', status);
    }
    final resolvedSubTotal = subTotal ?? transaction?.subTotal;
    if (resolvedSubTotal != null && targetId.isNotEmpty) {
      // An absolute subtotal supersedes any gathered cart delta; applying the
      // delta afterwards would add cart lines twice to a finished total.
      _discardPendingSubtotalDelta(targetId);
      cartLineDocCache.forget(targetId);
    }
    addUpdate('subTotal', resolvedSubTotal);
    addUpdate('taxAmount', transaction?.taxAmount);
    addUpdate('cashierName', cashierName);
    final resolvedUpdatedAt =
        updatedAt ?? transaction?.updatedAt ?? DateTime.now();
    final resolvedLastTouched =
        lastTouched ?? transaction?.lastTouched ?? DateTime.now();
    addUpdate('updatedAt', resolvedUpdatedAt);
    addUpdate('lastTouched', resolvedLastTouched);
    // Do not rewrite createdAt — report windows and ticket age use the original
    // sale date. Activity is tracked via updatedAt / lastTouched (park paths
    // already preserve createdAt explicitly).
    addUpdate('receiptFileName', transaction?.receiptFileName);
    addUpdate('cashReceived', cashReceived ?? transaction?.cashReceived);
    addUpdate('customerPhone', customerPhone ?? transaction?.customerPhone);
    addUpdate('customerType', customerType ?? transaction?.customerType);
    addUpdate('note', note ?? transaction?.note);
    addUpdate('customerId', customerId ?? transaction?.customerId);
    addUpdate('ticketName', ticketName ?? transaction?.ticketName);
    addUpdate('isLoan', isLoan ?? transaction?.isLoan);
    addUpdate('dueDate', transaction?.dueDate);
    addUpdate(
      'remainingBalance',
      remainingBalance ?? transaction?.remainingBalance,
    );

    // Crucial for resumption: update agent/device if transaction object is provided
    if (transaction != null) {
      addUpdate('agentId', transaction.agentId);
      addUpdate('deviceId', transaction.deviceId);
      addFieldUpdate(
        'attributedAgentUserId',
        transaction.attributedAgentUserId,
      );
      addFieldUpdate('agentCommissionType', transaction.agentCommissionType);
      addFieldUpdate('agentCommissionValue', transaction.agentCommissionValue);
      addFieldUpdate(
        'agentCommissionAmount',
        transaction.agentCommissionAmount,
      );
    }

    if (receiptType != null) addUpdate('receiptType', receiptType);
    // How RRA signed a TIN sale (set by RWTax). Never cleared once written.
    addUpdate('purchaseCodeSkipped', transaction?.purchaseCodeSkipped);
    if (ebmSynced != null) addUpdate('ebmSynced', ebmSynced);
    if (sarTyCd != null) addUpdate('sarTyCd', sarTyCd);
    if (reference != null) addUpdate('reference', reference);
    if (customerTin != null) addUpdate('customerTin', customerTin);
    if (customerBhfId != null) addUpdate('customerBhfId', customerBhfId);
    if (isRefunded != null) addUpdate('isRefunded', isRefunded);
    if (refundedAmount != null) addUpdate('refundedAmount', refundedAmount);
    if (refundReason != null) addUpdate('refundReason', refundReason);
    if (refundMethod != null) addUpdate('refundMethod', refundMethod);
    if (customerName != null) addUpdate('customerName', customerName);
    if (invoiceNumber != null) addUpdate('invoiceNumber', invoiceNumber);
    if (supplierId != null) addUpdate('supplierId', supplierId);
    if (receiptNumber != null) addUpdate('receiptNumber', receiptNumber);
    if (totalReceiptNumber != null)
      addUpdate('totalReceiptNumber', totalReceiptNumber);
    if (isProformaMode != null) addUpdate('isProformaMode', isProformaMode);
    if (sarNo != null) addUpdate('sarNo', sarNo);
    if (orgSarNo != null) addUpdate('orgSarNo', orgSarNo);
    if (receiptPrinted != null) addUpdate('receiptPrinted', receiptPrinted);
    if (isUnclassfied) addUpdate('isUnclassfied', isUnclassfied);
    if (isTrainingMode != null) addUpdate('isTrainingMode', isTrainingMode);
    if (reviewedBy != null) addUpdate('reviewedBy', reviewedBy);
    if (reviewedAt != null) addUpdate('reviewedAt', reviewedAt);
    if (handoverBy != null) addUpdate('handoverBy', handoverBy);
    if (handoverAt != null) addUpdate('handoverAt', handoverAt);

    if (updates.isEmpty) return;

    final newStatus = arguments['status'] as String?;
    final leavingPending = newStatus != null && newStatus != PENDING;

    // The prior row answers two questions: whether to prime the next pending
    // cart, and whether this write is the PENDING → settled transition that
    // owns the report date (see the createdAt re-stamp below).
    Map<String, dynamic>? priorRow;
    if (!skipDittoSync && leavingPending) {
      try {
        final pre = await ditto.store.execute(
          'SELECT * FROM transactions WHERE _id = :id OR id = :id',
          arguments: {'id': targetId},
        );
        if (pre.items.isNotEmpty) {
          priorRow = Map<String, dynamic>.from(pre.items.first.value);
        }
      } catch (e, s) {
        talker.warning(
          'updateTransaction: pre-read for pending ensure failed: $e',
          s,
        );
      }
    }
    // Unchanged gate: when the caller primes the next cart itself
    // (markTransactionAsCompleted → manageTransaction) we must not race it.
    final priorRowForEnsure = deferEnsureNextPendingCart ? null : priorRow;

    // The cart row this write is settling was minted by
    // [_ensureNextPendingCartIfNeeded] when the *previous* sale finished, so its
    // createdAt is that sale's timestamp — re-stamp it here, and only here. See
    // [posSettlementCreatedAtStamp] for the rule and why the stamp is local.
    if (priorRow != null) {
      final saleDate = posSettlementCreatedAtStamp(
        priorStatus: priorRow['status'] as String?,
        newStatus: newStatus,
        settledAt: resolvedLastTouched,
      );
      if (saleDate != null) addFieldUpdate('createdAt', saleDate);
    }

    final statusGuardClause = requireCurrentStatus != null
        ? ' AND status = :requireCurrentStatus'
        : '';
    if (requireCurrentStatus != null) {
      arguments['requireCurrentStatus'] = requireCurrentStatus;
    }

    final query =
        'UPDATE transactions SET ${updates.join(', ')} WHERE (_id = :id OR id = :id)$statusGuardClause';

    try {
      // Skip Ditto write if skipDittoSync is true (for batch operations)
      if (!skipDittoSync) {
        await ditto.store.execute(query, arguments: arguments);
        talker.info(
          'Updated transaction $targetId with ${updates.length} fields',
        );

        if (deferEnsureNextPendingCart &&
            newStatus != null &&
            newStatus != PENDING &&
            transaction != null) {
          // Caller primes next pending (markTransactionAsCompleted →
          // manageTransaction). Do not unawaited-ensure here — that raced the
          // caller and minted a twin PENDING / flipped Txn ID.
        } else if (priorRowForEnsure != null) {
          final priorRow = priorRowForEnsure;
          Future<void> ensureNextCart() async {
            try {
              if (await _priorRowWasActivePosPendingCart(priorRow)) {
                final branchId = priorRow['branchId'] as String?;
                final tt = priorRow['transactionType'] as String?;
                if (branchId != null &&
                    tt != null &&
                    _isPosCartTransactionType(tt)) {
                  final isExpense = _boolFromDitto(priorRow['isExpense']);
                  await _ensureNextPendingCartIfNeeded(
                    branchId: branchId,
                    transactionType: tt,
                    isExpense: isExpense,
                  );
                }
              }
            } catch (e, s) {
              talker.error(
                'Error ensuring next pending cart after updateTransaction: $e',
                s,
              );
            }
          }

          await ensureNextCart();
        }
      } else {
        // Still update local SQLite when skipping Ditto
        // await repository.execute(
        //   'UPDATE transactions SET ${updates.join(', ')} WHERE id = :id',
        //   arguments: arguments,
        // );
        talker.info(
          'Updated transaction $targetId with ${updates.length} fields (Ditto sync skipped)',
        );
      }
    } catch (e) {
      talker.error('Error updating transaction: $e');
      rethrow;
    }

    // Background Sync
    // _backgroundSync(
    //   (strategy) => strategy.updateTransaction(
    //     transaction: transaction,
    //     receiptType: receiptType,
    //     subTotal: subTotal,
    //     note: note,
    //     status: status,
    //     customerId: customerId,
    //     ebmSynced: ebmSynced,
    //     sarTyCd: sarTyCd,
    //     reference: reference,
    //     customerTin: customerTin,
    //     customerBhfId: customerBhfId,
    //     cashReceived: cashReceived,
    //     isRefunded: isRefunded,
    //     customerName: customerName,
    //     ticketName: ticketName,
    //     updatedAt: updatedAt,
    //     invoiceNumber: invoiceNumber,
    //     lastTouched: lastTouched,
    //     supplierId: supplierId,
    //     receiptNumber: receiptNumber,
    //     totalReceiptNumber: totalReceiptNumber,
    //     isProformaMode: isProformaMode,
    //     sarNo: sarNo,
    //     orgSarNo: orgSarNo,
    //     receiptPrinted: receiptPrinted,
    //     isUnclassfied: isUnclassfied,
    //     isTrainingMode: isTrainingMode,
    //     transactionId: transactionId,
    //     customerPhone: customerPhone,
    //   ),
    // );
  }

  @override
  Future<ITransaction?> getTransaction({
    String? sarNo,
    String? branchId,
    String? id,
    bool awaitRemote = false,
  }) async {
    try {
      final ditto = dittoHandle;
      if (ditto == null) {
        talker.error('Ditto not initialized for getTransaction');
        return null;
      }

      final args = <String, dynamic>{'branchId': branchId};
      var query = 'SELECT * FROM transactions WHERE branchId = :branchId';

      if (id != null && id.isNotEmpty) {
        query += ' AND (id = :id OR _id = :id)';
        args['id'] = id;
      }

      if (sarNo != null && sarNo.isNotEmpty) {
        query += ' AND sarNo = :sarNo';
        args['sarNo'] = sarNo;
      }

      query += ' ORDER BY lastTouched DESC LIMIT 1';

      final result = await ditto.store.execute(query, arguments: args);
      if (result.items.isEmpty) return null;

      final data = Map<String, dynamic>.from(result.items.first.value);
      return _convertFromDittoDocument(data);
    } catch (e, s) {
      talker.error('Error in Capella getTransaction: $e', s);
      return null;
    }
  }

  Map<String, dynamic> _pendingSaleCartArgs({
    required String branchId,
    required String agentId,
    required String deviceId,
    required String excludeTransactionId,
  }) {
    return {
      'branchId': branchId,
      'status': PENDING,
      'agentId': agentId,
      'deviceId': deviceId,
      'isExpense': false,
      'isOriginal': true,
      'excludeId': excludeTransactionId,
    };
  }

  static const _pendingSaleCartMutationChunkSize = 80;

  Future<Set<String>> _transactionIdsWithItems(
    List<String> candidateIds,
  ) async {
    if (candidateIds.isEmpty) return {};
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return {};

    final withItems = <String>{};
    // Chunk to keep DQL arg lists bounded (resume can see 100+ orphan carts).
    for (
      var i = 0;
      i < candidateIds.length;
      i += _pendingSaleCartMutationChunkSize
    ) {
      final end = (i + _pendingSaleCartMutationChunkSize < candidateIds.length)
          ? i + _pendingSaleCartMutationChunkSize
          : candidateIds.length;
      final chunk = candidateIds.sublist(i, end);
      final result = await ditto.store.execute(
        cartIdsWithLinesDql,
        arguments: {'ids': chunk},
      );
      for (final item in result.items) {
        final data = Map<String, dynamic>.from(item.value);
        final tid =
            data['transactionId'] as String? ??
            data['transaction_id'] as String?;
        if (tid != null && tid.isNotEmpty) withItems.add(tid);
      }
    }
    return withItems;
  }

  /// Applies deletes/re-parks in short write transactions so a large orphan
  /// backlog cannot hold the Ditto write lock for tens of seconds.
  Future<void> _applyPendingSaleCartMutations({
    required List<String> deleteIds,
    required List<Map<String, dynamic>> reparkRows,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized for pending sale cart mutations');
    }

    for (
      var i = 0;
      i < deleteIds.length;
      i += _pendingSaleCartMutationChunkSize
    ) {
      final end = (i + _pendingSaleCartMutationChunkSize < deleteIds.length)
          ? i + _pendingSaleCartMutationChunkSize
          : deleteIds.length;
      final chunk = deleteIds.sublist(i, end);
      await ditto.store.transaction((txn) async {
        await txn.execute(deleteCartLinesDql, arguments: {'ids': chunk});
        for (final id in chunk) {
          cartLineDocCache.forget(id.toString());
        }
        await txn.execute(deleteCartsDql, arguments: {'ids': chunk});
      });
    }

    if (reparkRows.isEmpty) return;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    for (
      var i = 0;
      i < reparkRows.length;
      i += _pendingSaleCartMutationChunkSize
    ) {
      final end = (i + _pendingSaleCartMutationChunkSize < reparkRows.length)
          ? i + _pendingSaleCartMutationChunkSize
          : reparkRows.length;
      final chunk = reparkRows.sublist(i, end);
      await ditto.store.transaction((txn) async {
        for (final row in chunk) {
          final id = row['id'] as String;
          // Prefer ticketName, then customerName (what the tickets list shows),
          // then a till-style ref — do not invent "Recovered" over a name that
          // was already on the row under customerName.
          final ticketName = pendingSaleCartReparkTicketName(
            id: id,
            ticketName: row['ticketName'] as String?,
            customerName: row['customerName'] as String?,
            reference: row['reference'],
            transactionNumber: row['transactionNumber'],
          );
          await txn.execute(
            'UPDATE transactions SET '
            'status = :status, ticketName = :ticketName, '
            'isOriginalTransaction = :isOriginal, '
            'updatedAt = :updatedAt, lastTouched = :lastTouched '
            'WHERE _id = :id OR id = :id',
            arguments: {
              'id': id,
              'status': PARKED,
              'ticketName': ticketName,
              'isOriginal': true,
              'updatedAt': nowIso,
              'lastTouched': nowIso,
            },
          );
        }
      });
    }
  }

  @override
  Future<void> clearPendingSaleCartsExcept({
    required String branchId,
    required String agentId,
    required String excludeTransactionId,
    bool deleteNonEmpty = false,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for clearPendingSaleCartsExcept');
        throw StateError(
          'Ditto not initialized for clearPendingSaleCartsExcept',
        );
      }

      final args = _pendingSaleCartArgs(
        branchId: branchId,
        agentId: agentId,
        deviceId: await resolveSaleDeviceId(),
        excludeTransactionId: excludeTransactionId,
      );

      // Classify with read-only queries first. The previous path ran one
      // item-existence SELECT per candidate *inside* a write transaction —
      // with ~100 orphan empty carts that held the Ditto write lock for
      // 50s+ and blocked resume.
      final selected = await ditto.store.execute(
        pendingSaleCartSiblingsDql,
        arguments: args,
      );
      final candidates = <Map<String, dynamic>>[];
      for (final item in selected.items) {
        final data = Map<String, dynamic>.from(item.value);
        final id = _dittoDocumentId(data);
        if (id != null && id.isNotEmpty) {
          data['id'] = id;
          candidates.add(data);
        }
      }

      if (candidates.isEmpty) {
        talker.info('clearPendingSaleCartsExcept: no pending sale carts');
        return;
      }

      // Always check line items for every sibling, [deleteNonEmpty] included:
      // a resumed ticket with lines is re-parked even on user switch. Stale
      // subTotal / customer name alone used to skip this lookup and get
      // re-parked as mystery tickets on the till list.
      final idsWithItems = await _transactionIdsWithItems(<String>[
        for (final row in candidates) row['id'] as String,
      ]);

      final classified = classifyPendingSaleCarts(
        candidates: candidates,
        idsWithItems: idsWithItems,
        deleteNonEmpty: deleteNonEmpty,
      );

      if (classified.deleteIds.isEmpty && classified.reparkRows.isEmpty) {
        return;
      }

      await _applyPendingSaleCartMutations(
        deleteIds: classified.deleteIds,
        reparkRows: classified.reparkRows,
      );

      talker.info(
        'clearPendingSaleCartsExcept: deleted=${classified.deleteIds.length} '
        'reparked=${classified.reparkRows.length} deleteNonEmpty=$deleteNonEmpty',
      );
    } catch (e, s) {
      talker.error('clearPendingSaleCartsExcept: $e', s);
      rethrow;
    }
  }

  Future<double> _sumLineItemsSubTotal(String transactionId) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return 0.0;

    final result = await ditto.store.execute(
      'SELECT * FROM transaction_items WHERE transactionId = :id',
      arguments: {'id': transactionId},
    );
    var sum = 0.0;
    for (final item in result.items) {
      final data = Map<String, dynamic>.from(item.value);
      final price = (data['price'] as num?)?.toDouble() ?? 0.0;
      final qty = (data['qty'] as num?)?.toDouble() ?? 0.0;
      sum += data['totAmt'] as num? ?? (price * qty);
    }
    return sum;
  }

  Future<String?> _otherParkedTicketIdForCustomer({
    required String customerId,
    required String branchId,
    required String excludeId,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return null;

    final result = await ditto.store.execute(
      'SELECT id FROM transactions WHERE customerId = :customerId '
      'AND status = :status AND branchId = :branchId AND id != :excludeId '
      'LIMIT 1',
      arguments: {
        'customerId': customerId,
        'status': PARKED,
        'branchId': branchId,
        'excludeId': excludeId,
      },
    );
    if (result.items.isEmpty) return null;
    final data = Map<String, dynamic>.from(result.items.first.value);
    return _dittoDocumentId(data);
  }

  /// True when [id] is PENDING under a sale device id other than [deviceId]
  /// (default: this one) — resumed on another till or by another user.
  ///
  /// [otherUserOnly] also requires the row's `agentId` to be someone else.
  /// The sale device id is not stable on one install (Ditto init re-stamps
  /// `deviceName`), so an own cart can carry an older id of this till; only
  /// a different agent proves another till took it.
  Future<bool> _ticketHeldByAnotherDevice(
    dynamic ditto,
    String id, {
    String? deviceId,
    bool otherUserOnly = false,
  }) async {
    final result = await ditto.store.execute(
      'SELECT status, deviceId, agentId FROM transactions '
      'WHERE _id = :id OR id = :id LIMIT 1',
      arguments: {'id': id},
    );
    if (result.items.isEmpty) return false;
    final row = Map<String, dynamic>.from(result.items.first.value);
    // An earlier sale device id of this same till is not "another device".
    if (isOwnSaleDeviceId(row['deviceId'] as String?)) return false;
    if (otherUserOnly) {
      final rowAgent = (row['agentId'] as String?)?.trim() ?? '';
      final me = ProxyService.box.getUserId();
      if (rowAgent.isEmpty || me == null || rowAgent == me) return false;
    }
    return ticketOpenOnAnotherDevice(
      status: row['status'] as String?,
      ticketDeviceId: row['deviceId'] as String?,
      deviceId: deviceId ?? await resolveSaleDeviceId(),
    );
  }

  @override
  Future<void> parkSaleTicketFast({
    required ITransaction transaction,
    required String ticketName,
    required String ticketNote,
    String? customerId,
    bool sendToKitchen = false,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for parkSaleTicketFast');
      throw StateError('Ditto not initialized for parkSaleTicketFast');
    }

    final targetId = transaction.id;
    final branchId = transaction.branchId ?? ProxyService.box.getBranchId()!;
    final now = DateTime.now();
    final nowIso = now.toUtc().toIso8601String();
    // Report windows compare local wall-clock strings — see the createdAt note
    // on [setClauses] below.
    final nowLocalIso = now.toIso8601String();

    // A resumed ticket another till has taken over is still PENDING — on that
    // till. The re-park-on-exit paths (Back to new sale, leaving mobile
    // checkout, collecting a different ticket) would otherwise pull it back
    // out from under the till now ringing it up. Treat it as already gone.
    // Another *user* only: parking your own cart must never no-op because the
    // cart carries an older sale device id of this same till.
    if (await _ticketHeldByAnotherDevice(
      ditto,
      targetId,
      otherUserOnly: true,
    )) {
      talker.warning(
        'parkSaleTicketFast: $targetId is open on another till; not re-parking',
      );
      return;
    }

    // Ensure peers subscribed to this branch can pull the PARKED update.
    // Pending-cart sync alone is deviceId+PENDING and does not match parks.
    try {
      final preparedBranch = prepareDqlSyncSubscription(
        'SELECT * FROM transactions WHERE branchId = :branchId',
        {'branchId': branchId},
      );
      SharedSyncSubscriptions.register(
        ditto,
        preparedBranch.dql,
        arguments: preparedBranch.arguments,
      );
    } catch (e, st) {
      talker.warning(
        'parkSaleTicketFast: branch-wide sync subscription failed: $e\n$st',
      );
    }

    if (customerId != null && customerId.isNotEmpty) {
      final otherId = await _otherParkedTicketIdForCustomer(
        customerId: customerId,
        branchId: branchId,
        excludeId: targetId,
      );
      if (otherId != null) {
        final other = await getTransaction(id: otherId, branchId: branchId);
        if (other != null) {
          await mergeTransactions(from: transaction, to: other);
          // Do not set PARKED on [from] — it was deleted. Loan linking skips
          // (status never PARKED on this object). Cart clear still runs via UI.
          talker.info(
            'parkSaleTicketFast: merged ${transaction.id} into ${other.id}',
          );
          // The merged-away ticket may already be on the Kitchen Display
          // (a re-park); move it onto the ticket it merged into rather than
          // leave a card whose ticket no longer exists.
          final carriedFromKitchen = await _retireKitchenOrderOnMerge(
            ditto,
            transaction.id,
          );
          if (sendToKitchen || carriedFromKitchen) {
            await _sendParkedTicketToKitchen(
              ditto,
              other.id,
              branchId,
              sentBy: transaction.agentId,
            );
          }
          unawaited(
            manageTransaction(
              branchId: branchId,
              transactionType: SALE,
              isExpense: false,
            ),
          );
          return;
        }
      }
    }

    transaction.status = PARKED;
    transaction.ticketName = ticketName.trim();
    transaction.note = ticketNote;

    // Do not write subTotal=0 when the in-memory cart is stale — KDS/tickets
    // streams filter on `subTotal > 0` and would hide the parked ticket.
    var subTotal = transaction.subTotal ?? 0.0;
    if (subTotal <= 0) {
      subTotal = await _sumLineItemsSubTotal(targetId);
      if (subTotal > 0) {
        transaction.subTotal = subTotal;
      }
    }

    if (subTotal <= 0) {
      throw StateError(
        'Cannot park ticket $targetId: subTotal is 0 (cart empty or not synced). '
        'Retry after cart lines finish saving.',
      );
    }
    // Past the guard: this park is writing an absolute subtotal, so a gathered
    // cart delta must not land on top of it afterwards.
    _discardPendingSubtotalDelta(targetId);
    cartLineDocCache.forget(targetId);

    // POS tickets list filters `isOriginalTransaction = true`; ensure park
    // always lands in that set (kitchen already skips this check).
    transaction.isOriginalTransaction = true;
    transaction.createdAt = now;

    // Park is this ticket's transition out of the shared pending cart, whose
    // createdAt is the *previous* sale's timestamp (see the re-stamp in
    // [updateTransaction]) — so stamp the ticket's real open time here, or a
    // parked ticket files under the wrong day in Transaction Reports. Local,
    // not UTC, to match the report window's wall-clock string bounds.
    // [resumeSaleTicketFast] deliberately leaves createdAt alone; the later
    // PENDING → COMPLETE write re-stamps it to the settlement date.
    //
    // Till "sent N min ago" uses lastTouched captured into SettlingTillTicket
    // at Collect (before resume bumps it), so it is unaffected.
    final setClauses = <String>[
      'status = :status',
      'ticketName = :ticketName',
      'note = :note',
      'isLoan = :isLoan',
      'isOriginalTransaction = :isOriginal',
      'createdAt = :createdAt',
      'updatedAt = :updatedAt',
      'lastTouched = :lastTouched',
      'subTotal = :subTotal',
    ];
    final args = <String, dynamic>{
      'id': targetId,
      'status': PARKED,
      'ticketName': ticketName.trim(),
      'note': ticketNote,
      'isLoan': transaction.isLoan ?? false,
      'isOriginal': true,
      'createdAt': nowLocalIso,
      'updatedAt': nowIso,
      'lastTouched': nowIso,
      'subTotal': subTotal,
    };

    if (transaction.cashReceived != null) {
      setClauses.add('cashReceived = :cashReceived');
      args['cashReceived'] = transaction.cashReceived;
    }
    if (customerId != null) {
      setClauses.add('customerId = :customerId');
      args['customerId'] = customerId;
    }
    if (transaction.dueDate != null) {
      setClauses.add('dueDate = :dueDate');
      args['dueDate'] = transaction.dueDate!.toUtc().toIso8601String();
    }
    if (transaction.isLoan == true) {
      final paid = transaction.cashReceived ?? 0.0;
      final remaining = subTotal - paid;
      final loanRemaining = remaining < 0 ? 0.0 : remaining;
      transaction.originalLoanAmount = subTotal;
      transaction.remainingBalance = loanRemaining;
      setClauses.add('originalLoanAmount = :originalLoanAmount');
      setClauses.add('remainingBalance = :remainingBalance');
      args['originalLoanAmount'] = subTotal;
      args['remainingBalance'] = loanRemaining;
    }

    await ditto.store.execute(
      'UPDATE transactions SET ${setClauses.join(', ')} '
      'WHERE _id = :id OR id = :id',
      arguments: args,
    );

    if (sendToKitchen) {
      // The parking agent is who sent it.
      await _sendParkedTicketToKitchen(
        ditto,
        targetId,
        branchId,
        sentBy: transaction.agentId,
      );
    }

    final transactionType = transaction.transactionType ?? SALE;
    if (_isPosCartTransactionType(transactionType)) {
      unawaited(
        _ensureNextPendingCartIfNeeded(
          branchId: branchId,
          transactionType: transactionType,
          isExpense: transaction.isExpense ?? false,
        ),
      );
    }
  }

  /// Puts this device's resumed tickets back in the Tickets list.
  ///
  /// Resume flips a ticket to PENDING, and only the in-memory pin keeps it as
  /// the cart. After a restart (or a user switch) nothing points at it any
  /// more: the pending observer emits whichever cart was touched last, and the
  /// Tickets list only shows PARKED rows, so the ticket was effectively lost.
  /// Runs once per process per `branch|agent`, before the pending observer
  /// first emits, so it never re-parks the ticket a live session is ringing up.
  ///
  /// Scoped by [deviceId] only, not agent — though the sale device id embeds
  /// the user, so in practice this is "this user on this install". Another
  /// user's resumed ticket shows in the Tickets list as open on another till
  /// (`includeResumed`) and can be taken over from there.
  /// Only rows with local lines are re-parked —
  /// a line-less row is left for its lines to replicate, never made into an
  /// empty "mystery" ticket.
  Future<void> reparkOrphanedResumedTickets({
    required String branchId,
    required String deviceId,
  }) async {
    final sweepKey = _resumedTicketSweepKey(branchId, deviceId);
    if (!_resumedTicketSweepDone.add(sweepKey)) return;
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return;

    try {
      final selected = await ditto.store.execute(
        resumedTicketSweepDql,
        arguments: {
          'branchId': branchId,
          'status': PENDING,
          'deviceId': deviceId,
          'isExpense': false,
          'isOriginal': true,
        },
      );
      final resumed = <Map<String, dynamic>>[];
      for (final item in selected.items) {
        final data = Map<String, dynamic>.from(item.value);
        final id = _dittoDocumentId(data);
        if (id == null || id.isEmpty) continue;
        if (!_isPosCartTransactionType(data['transactionType'] as String?)) {
          continue;
        }
        data['id'] = id;
        if (isResumedPendingTicketRow(data)) resumed.add(data);
      }
      if (resumed.isEmpty) return;

      final idsWithItems = await _transactionIdsWithItems(<String>[
        for (final row in resumed) row['id'] as String,
      ]);
      final reparkRows = [
        for (final row in resumed)
          if (idsWithItems.contains(row['id'])) row,
      ];
      if (reparkRows.isEmpty) return;

      await _applyPendingSaleCartMutations(
        deleteIds: const [],
        reparkRows: reparkRows,
      );
      talker.info(
        'reparkOrphanedResumedTickets: re-parked ${reparkRows.length} resumed '
        'ticket(s) on branch=$branchId '
        '(${reparkRows.map((r) => r['id']).join(', ')})',
      );
    } catch (e, s) {
      // Let a later subscription retry rather than skip the sweep for good.
      _resumedTicketSweepDone.remove(sweepKey);
      talker.error('reparkOrphanedResumedTickets: $e', s);
    }
  }

  @override
  Future<void> resumeSaleTicketFast({
    required ITransaction ticket,
    required String agentId,
    required String deviceId,
    required String branchId,
    bool takeOver = false,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for resumeSaleTicketFast');
      throw StateError('Ditto not initialized for resumeSaleTicketFast');
    }

    // Refuse a ticket another till already resumed. The list that offered it
    // can be stale (that device's write had not synced here yet), so check
    // the row itself. [takeOver] is the explicit, confirmed exception: the
    // Tickets list's "Take over" on a ticket shown open on another till.
    if (!takeOver &&
        await _ticketHeldByAnotherDevice(
          ditto,
          ticket.id,
          deviceId: deviceId,
        )) {
      talker.warning(
        'resumeSaleTicketFast: ${ticket.id} is already PENDING on another '
        'device; refusing resume on $deviceId',
      );
      throw TicketOpenElsewhereException(ticket.id);
    }

    // This session now owns a resumed ticket, so the startup sweep must never
    // re-park it — even when the POS pending observer subscribes only after
    // this resume. Older resumed siblings are re-parked by the cleanup below.
    _resumedTicketSweepDone.add(_resumedTicketSweepKey(branchId, deviceId));

    final nowIso = DateTime.now().toUtc().toIso8601String();
    // Do NOT touch createdAt here: resume is not a settlement. The row keeps
    // the park stamp until the PENDING → COMPLETE write re-stamps it to the
    // settlement date. Till "sent N min ago" is stamped onto
    // SettlingTillTicket from lastTouched *before* this resume write.
    //
    // Resume the ticket *before* sibling-cart cleanup. Cleanup used to run
    // first and hold the Ditto write lock for 50s+ while classifying ~100
    // orphan empty carts one query at a time — the resume UPDATE never ran
    // until that finished, so the UI felt hung.
    await ditto.store.execute(
      'UPDATE transactions SET '
      'status = :status, agentId = :agentId, deviceId = :deviceId, '
      'updatedAt = :updatedAt, lastTouched = :lastTouched '
      'WHERE _id = :id OR id = :id',
      arguments: {
        'id': ticket.id,
        'status': PENDING,
        'agentId': agentId,
        'deviceId': deviceId,
        'updatedAt': nowIso,
        'lastTouched': nowIso,
      },
    );

    // Do not block UI handoff on orphan-cart cleanup. A large backlog of empty
    // pending carts (100+) can still take a second or two to delete even with
    // batched reads; settling/pin paths key off [ticket.id] so a brief twin
    // pending row is safe.
    unawaited(
      clearPendingSaleCartsExcept(
        branchId: branchId,
        agentId: agentId,
        excludeTransactionId: ticket.id,
      ).catchError((Object e, StackTrace s) {
        talker.error('resumeSaleTicketFast cleanup: $e', s);
      }),
    );
  }

  @override
  Future<void> updateKitchenOrderStatusFast({
    required String transactionId,
    required String status,
    DateTime? dueDate,
    bool clearDueDate = false,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for updateKitchenOrderStatusFast');
      return;
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final setClauses = <String>[
      'status = :status',
      'updatedAt = :updatedAt',
      'lastTouched = :lastTouched',
    ];
    final args = <String, dynamic>{
      'id': transactionId,
      'status': status,
      'updatedAt': nowIso,
      'lastTouched': nowIso,
    };

    if (clearDueDate) {
      setClauses.add('dueDate = NULL');
    } else if (dueDate != null) {
      setClauses.add('dueDate = :dueDate');
      args['dueDate'] = dueDate.toUtc().toIso8601String();
    }

    await ditto.store.execute(
      'UPDATE transactions SET ${setClauses.join(', ')} '
      'WHERE _id = :id OR id = :id',
      arguments: args,
    );
  }

  /// Park's "Send to kitchen". The park already landed, so a failure here is
  /// logged rather than thrown — failing the park would invite a second park
  /// of the same cart. The ticket card's Send to kitchen action retries it.
  Future<void> _sendParkedTicketToKitchen(
    dynamic ditto,
    String ticketId,
    String branchId, {
    String? sentBy,
  }) async {
    try {
      _registerKitchenOrdersSubscription(ditto, branchId);
      await sendTicketToKitchenOnStore(
        ditto.store,
        transactionId: ticketId,
        branchId: branchId,
        sentBy: sentBy,
      );
    } catch (e, s) {
      talker.error(
        'parkSaleTicketFast: send to kitchen failed for $ticketId: $e',
        s,
      );
    }
  }

  /// Marks [fromId]'s kitchen order served after a merge deleted the ticket.
  /// True when there was one still on the display.
  Future<bool> _retireKitchenOrderOnMerge(dynamic ditto, String fromId) async {
    try {
      final existing = await kitchenOrderOnStore(ditto.store, fromId);
      if (existing == null || existing.stage == KitchenStage.served) {
        return false;
      }
      await updateKitchenStageOnStore(
        ditto.store,
        transactionId: fromId,
        stage: KitchenStage.served,
      );
      return true;
    } catch (e, s) {
      talker.error('parkSaleTicketFast: kitchen hand-over failed: $e', s);
      return false;
    }
  }

  void _registerKitchenOrdersSubscription(dynamic ditto, String branchId) {
    final prepared = prepareDqlSyncSubscription(
      kitchenOrdersBranchSubscriptionDql,
      {'branchId': branchId},
    );
    registerSyncSubscriptionAfterFirstPaint(
      ditto,
      prepared.dql,
      arguments: prepared.arguments,
      label: 'kitchenOrdersStream',
    );
  }

  dynamic _requireKitchenDitto(String caller) {
    final ditto = dittoHandle;
    if (ditto == null) {
      talker.error('Ditto not initialized for $caller');
      throw StateError('Ditto not initialized for $caller');
    }
    return ditto;
  }

  @override
  Stream<List<KitchenOrderView>> kitchenOrdersStream({
    required String branchId,
  }) {
    final dynamic ditto;
    try {
      ditto = _requireKitchenDitto('kitchenOrdersStream');
      _registerKitchenOrdersSubscription(ditto, branchId);
      // Tickets live in `transactions`; peers need the branch subscription to
      // pull tickets parked on another device.
      final preparedTx = prepareDqlSyncSubscription(
        'SELECT * FROM transactions WHERE branchId = :branchId',
        {'branchId': branchId},
      );
      registerSyncSubscriptionAfterFirstPaint(
        ditto,
        preparedTx.dql,
        arguments: preparedTx.arguments,
        label: 'kitchenOrdersStream',
      );
    } catch (e, s) {
      return Stream.error(e, s);
    }

    // Two observers: `kitchen_orders` decides which orders are on the
    // display; a second one, over just those ticket ids, keeps each card's
    // ticket (name, lines total, payment) live. The ticket observer is only
    // re-registered when the set of ids changes, not on every stage move.
    // Single-subscription + onListen, as in [openPosTicketsTransactionsStream].
    TrackedDittoObserver? kitchenObserver;
    TrackedDittoObserver? ticketObserver;
    var cancelled = false;
    var listenStarted = false;
    var orders = const <KitchenOrder>[];
    var tickets = <String, ITransaction>{};
    var watchedIds = <String>{};
    var ticketsLoaded = false;
    var ticketGeneration = 0;

    late final StreamController<List<KitchenOrderView>> controller;

    void emit() {
      if (cancelled || controller.isClosed) return;
      controller.add([
        for (final order in orders)
          KitchenOrderView(order: order, ticket: tickets[order.transactionId]),
      ]);
    }

    Map<String, ITransaction> convertTickets(dynamic queryResult) {
      final byId = <String, ITransaction>{};
      for (final item in queryResult.items) {
        try {
          final ticket = _convertFromDittoDocument(
            Map<String, dynamic>.from(item.value),
          );
          byId[ticket.id] = ticket;
        } catch (e) {
          talker.error('kitchenOrdersStream: bad ticket doc: $e');
        }
      }
      return byId;
    }

    Future<void> watchTickets(Set<String> ids) async {
      final generation = ++ticketGeneration;
      watchedIds = ids;
      ticketsLoaded = false;
      final previous = ticketObserver;
      ticketObserver = null;
      await cancelDittoStoreObserver(previous);
      if (cancelled || generation != ticketGeneration) return;

      if (ids.isEmpty) {
        tickets = {};
        ticketsLoaded = true;
        emit();
        return;
      }
      final args = {'ids': ids.toList()};
      ticketObserver = registerTrackedObserver(
        ditto: ditto,
        name: 'kitchenOrdersStream.tickets',
        collection: 'transactions',
        query: kitchenTicketsDql,
        arguments: args,
        onChange: (queryResult) {
          if (cancelled || generation != ticketGeneration) return;
          tickets = convertTickets(queryResult);
          emit();
        },
      );
      final snapshot = await ditto.store.execute(
        kitchenTicketsDql,
        arguments: args,
      );
      if (cancelled || generation != ticketGeneration) return;
      tickets = convertTickets(snapshot);
      ticketsLoaded = true;
      emit();
    }

    void onOrders(dynamic queryResult) {
      if (cancelled) return;
      orders = kitchenOrdersFromResult(queryResult);
      final ids = {for (final o in orders) o.transactionId};
      final sameIds =
          ids.length == watchedIds.length && ids.containsAll(watchedIds);
      if (ticketsLoaded && sameIds) {
        // A stage move: tickets are already loaded, emit straight away.
        emit();
      } else {
        // Emit once the new tickets are loaded, so a card never renders
        // without its ticket for a frame.
        unawaited(
          watchTickets(ids).catchError((Object e, StackTrace s) {
            talker.error('kitchenOrdersStream: ticket load failed: $e', s);
          }),
        );
      }
    }

    controller = StreamController<List<KitchenOrderView>>(
      onListen: () {
        if (listenStarted) return;
        listenStarted = true;
        unawaited(() async {
          try {
            final args = activeKitchenOrdersArgs(branchId);
            kitchenObserver = registerTrackedObserver(
              ditto: ditto,
              name: 'kitchenOrdersStream',
              collection: KitchenOrder.collection,
              query: activeKitchenOrdersDql,
              arguments: args,
              onChange: onOrders,
            );
            final snapshot = await ditto.store.execute(
              activeKitchenOrdersDql,
              arguments: args,
            );
            onOrders(snapshot);
          } catch (e, s) {
            talker.error('kitchenOrdersStream setup failed: $e', s);
            if (!cancelled && !controller.isClosed) controller.addError(e, s);
          }
        }());
      },
      onCancel: () async {
        cancelled = true;
        await cancelDittoStoreObserver(kitchenObserver);
        await cancelDittoStoreObserver(ticketObserver);
        if (!controller.isClosed) await controller.close();
      },
    );
    return controller.stream;
  }

  @override
  Stream<Map<String, KitchenStage>> kitchenOrderStagesStream({
    required String branchId,
  }) {
    final dynamic ditto;
    try {
      ditto = _requireKitchenDitto('kitchenOrderStagesStream');
      _registerKitchenOrdersSubscription(ditto, branchId);
    } catch (e, s) {
      return Stream.error(e, s);
    }

    TrackedDittoObserver? observer;
    var cancelled = false;
    var listenStarted = false;
    late final StreamController<Map<String, KitchenStage>> controller;

    void emit(dynamic queryResult) {
      if (cancelled || controller.isClosed) return;
      controller.add({
        for (final o in kitchenOrdersFromResult(queryResult))
          o.transactionId: o.stage,
      });
    }

    controller = StreamController<Map<String, KitchenStage>>(
      onListen: () {
        if (listenStarted) return;
        listenStarted = true;
        unawaited(() async {
          try {
            // Served in the last day still tags an open ticket "ready for
            // payment"; older served docs are history and stay out.
            final args = kitchenTicketTagsArgs(
              branchId,
              DateTime.now().subtract(const Duration(hours: 24)),
            );
            observer = registerTrackedObserver(
              ditto: ditto,
              name: 'kitchenOrderStagesStream',
              collection: KitchenOrder.collection,
              query: kitchenTicketTagsDql,
              arguments: args,
              onChange: emit,
            );
            emit(
              await ditto.store.execute(kitchenTicketTagsDql, arguments: args),
            );
          } catch (e, s) {
            talker.error('kitchenOrderStagesStream setup failed: $e', s);
            if (!cancelled && !controller.isClosed) controller.add(const {});
          }
        }());
      },
      onCancel: () async {
        cancelled = true;
        await cancelDittoStoreObserver(observer);
        if (!controller.isClosed) await controller.close();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> sendTicketToKitchen({
    required String transactionId,
    required String branchId,
    String? sentBy,
  }) async {
    final ditto = _requireKitchenDitto('sendTicketToKitchen');
    _registerKitchenOrdersSubscription(ditto, branchId);
    await sendTicketToKitchenOnStore(
      ditto.store,
      transactionId: transactionId,
      branchId: branchId,
      sentBy: sentBy,
    );
  }

  @override
  Future<void> updateKitchenStage({
    required String transactionId,
    required KitchenStage stage,
    DateTime? dueDate,
    bool clearDueDate = false,
  }) async {
    final ditto = _requireKitchenDitto('updateKitchenStage');
    await updateKitchenStageOnStore(
      ditto.store,
      transactionId: transactionId,
      stage: stage,
      dueDate: dueDate,
      clearDueDate: clearDueDate,
    );
  }

  @override
  Future<int> repairLegacyKitchenStatuses({required String branchId}) async {
    final ditto = _requireKitchenDitto('repairLegacyKitchenStatuses');
    final repaired = await repairLegacyKitchenStatusesOnStore(
      ditto.store,
      branchId: branchId,
    );
    if (repaired > 0) {
      talker.info(
        'repairLegacyKitchenStatuses: returned $repaired kitchen-stranded '
        'ticket(s) to parked in branch $branchId',
      );
    }
    return repaired;
  }

  @override
  Future<bool> deleteTransaction({required ITransaction transaction}) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for deleteTransaction');
        return false;
      }

      // Delete the transaction
      await ditto.store.execute(
        'DELETE FROM transactions WHERE _id = :id OR id = :id',
        arguments: {'id': transaction.id},
      );

      // Delete related items
      await ditto.store.execute(
        'DELETE FROM transaction_items WHERE transactionId = :id',
        arguments: {'id': transaction.id},
      );
      cartLineDocCache.forget(transaction.id);

      talker.info(
        'Successfully deleted transaction and items: ${transaction.id}',
      );

      // Background Sync
      // _backgroundSync(
      //   (strategy) => strategy.deleteTransaction(transaction: transaction),
      // );

      return true;
    } catch (e) {
      talker.error('Error deleting transaction: $e');
      return false;
    }
  }

  // TODO(ditto-migration): port `migrateToNewDateTime` to Ditto.
  @override
  Future<bool> migrateToNewDateTime({required String branchId}) async {
    return ProxyService.legacyStrategy.migrateToNewDateTime(branchId: branchId);
  }

  @override
  Future<ITransaction?> pendingTransactionFuture({
    String? branchId,
    required String transactionType,
    bool forceRealData = true,
    required bool isExpense,
  }) async {
    if (!forceRealData) {
      return DummyTransactionGenerator.generateDummyTransactions(
        count: 1,
        branchId: branchId ?? "1",
        status: PENDING,
        transactionType: transactionType,
      ).firstOrNull;
    }
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for pendingTransactionFuture');
      return null;
    }
    final bid = branchId ?? ProxyService.box.getBranchId();
    if (bid == null || bid.isEmpty) {
      talker.error('Branch ID is required for pendingTransactionFuture');
      return null;
    }
    await _ensureNextPendingCartIfNeeded(
      branchId: bid,
      transactionType: transactionType,
      isExpense: isExpense,
    );
    return manageTransaction(
      transactionType: transactionType,
      isExpense: isExpense,
      branchId: bid,
      status: PENDING,
    );
  }

  // TODO(ditto-migration): port `transactionsAndItems` to Ditto.
  @override
  Future<List<TransactionWithItems>> transactionsAndItems({
    DateTime? startDate,
    DateTime? endDate,
    String? status,
    String? transactionType,
    String? branchId,
    bool isCashOut = false,
    bool fetchRemote = false,
    String? id,
    bool? isExpense,
    FilterType? filterType,
    bool includeZeroSubTotal = false,
    bool includePending = false,
    bool includeParked = false,
    bool skipOriginalTransactionCheck = false,
  }) async {
    return ProxyService.legacyStrategy.transactionsAndItems(
      startDate: startDate,
      endDate: endDate,
      status: status,
      transactionType: transactionType,
      branchId: branchId,
      isCashOut: isCashOut,
      fetchRemote: fetchRemote,
      id: id,
      isExpense: isExpense,
      filterType: filterType,
      includeZeroSubTotal: includeZeroSubTotal,
      includePending: includePending,
      includeParked: includeParked,
      skipOriginalTransactionCheck: skipOriginalTransactionCheck,
    );
  }

  @override
  Future<Sar?> getSar({required String branchId}) async {
    return resolveSarForBranch(
      branchId: branchId,
      ditto: DittoService.instance.dittoInstance,
    );
  }

  @override
  Future<double?> getTotalPaidForTransaction({
    required String transactionId,
    required String branchId,
    String? excludePaymentMethod,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for getTotalPaidForTransaction');
        throw Exception('Ditto not initialized for getTotalPaidForTransaction');
      }

      ensureTransactionPaymentRecordsSyncSubscription(ditto);

      final query =
          'SELECT * FROM transaction_payment_records WHERE transactionId = :transactionId';
      final arguments = {'transactionId': transactionId};

      final queryResult = await ditto.store.execute(
        query,
        arguments: arguments,
      );

      if (queryResult.items.isEmpty) {
        return 0.0;
      }

      double total = 0.0;
      for (final item in queryResult.items) {
        final data = Map<String, dynamic>.from(item.value);
        final method = data['paymentMethod'] as String?;
        if (excludePaymentMethod != null &&
            paymentMethodEqualsIgnoreCase(method, excludePaymentMethod)) {
          continue;
        }
        total += parsePaymentAmount(data['amount']);
      }

      talker.info('Total paid for transaction $transactionId: $total');
      return total;
    } catch (e, s) {
      talker.error('Error getting total paid for transaction: $e', s);
      throw Exception('Failed to get total paid: $e');
    }
  }

  @override
  Future<Map<String, TransactionPaymentSums>> getPaymentSumsByTransactionIds(
    List<String> transactionIds, {
    required String branchId,
  }) async {
    if (transactionIds.isEmpty) return {};
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error(
          'Ditto not initialized for getPaymentSumsByTransactionIds',
        );
        throw Exception(
          'Ditto not initialized for getPaymentSumsByTransactionIds',
        );
      }

      ensureTransactionPaymentRecordsSyncSubscription(ditto);

      final placeholders = transactionIds
          .asMap()
          .entries
          .map((e) => ':t${e.key}')
          .join(', ');
      final arguments = <String, dynamic>{
        for (var i = 0; i < transactionIds.length; i++)
          't$i': transactionIds[i],
      };

      final query =
          'SELECT * FROM transaction_payment_records WHERE transactionId IN ($placeholders)';
      final queryResult = await ditto.store.execute(
        query,
        arguments: arguments,
      );

      final byId = <String, ({double byHand, double credit, int count})>{
        for (final id in transactionIds)
          id: (byHand: 0.0, credit: 0.0, count: 0),
      };

      for (final item in queryResult.items) {
        final data = Map<String, dynamic>.from(item.value);
        final tid = data['transactionId'] as String?;
        if (tid == null || !byId.containsKey(tid)) continue;

        final amt = parsePaymentAmount(data['amount']);
        final method = data['paymentMethod'] as String?;
        final bucket = byId[tid]!;
        byId[tid] = (
          byHand: bucket.byHand + (paymentMethodIsCredit(method) ? 0.0 : amt),
          credit: bucket.credit + (paymentMethodIsCredit(method) ? amt : 0.0),
          count: bucket.count + 1,
        );
      }

      return {
        for (final id in transactionIds)
          id: TransactionPaymentSums(
            byHand: byId[id]!.byHand,
            credit: byId[id]!.credit,
            hasAnyRecord: byId[id]!.count > 0,
          ),
      };
    } catch (e, s) {
      talker.error('Error in getPaymentSumsByTransactionIds: $e', s);
      rethrow;
    }
  }

  /// WHERE clause matching [transactionsStream] Transaction Reports semantics:
  /// branch-wide (all cashiers), [createdAt] window, adjustment filter,
  /// COMPLETE+PARKED plus refunded sales, which still count what the customer
  /// kept (drops WAITING_MOMO for stable paging aligned with UI scope). Intentionally NOT agent-scoped so the report and its KPIs cover
  /// every cashier in the branch, matching the branch-wide line-item totals.
  ({String clause, Map<String, dynamic> arguments})
  _transactionsReportPagingWhere({
    required DateTime startDate,
    required DateTime endDate,
    required String branchId,
  }) {
    final localStartDate = DateTime(
      startDate.year,
      startDate.month,
      startDate.day,
    );
    final localEndDate = DateTime(
      endDate.year,
      endDate.month,
      endDate.day,
      23,
      59,
      59,
      999,
    );
    final whereClauses = <String>[
      '(status = :statusComplete OR status = :statusParked '
          'OR status = :statusRefunded OR status = :statusPartlyRefunded)',
      'subTotal > 0',
      'branchId = :branchId',
      'transactionType != :adjustmentType',
      'createdAt >= :startDate AND createdAt <= :endDate',
    ];
    final arguments = <String, dynamic>{
      'statusComplete': COMPLETE,
      'statusParked': PARKED,
      // [reportRefundedSaleStatuses]
      'statusRefunded': 'refunded',
      'statusPartlyRefunded': 'partially_refunded',
      'branchId': branchId,
      'adjustmentType': 'Adjustment',
      'startDate': localStartDate.toIso8601String(),
      'endDate': localEndDate.toIso8601String(),
    };
    return (clause: whereClauses.join(' AND '), arguments: arguments);
  }

  /// Rows in the Transaction Reports paging window (local Ditto replica).
  Future<int> countTransactionsReportPagingWindow({
    required DateTime startDate,
    required DateTime endDate,
    required String branchId,
    required bool forceRealData,
  }) async {
    if (!forceRealData) {
      return DummyTransactionGenerator.generateDummyTransactions(
        count: 100,
        branchId: branchId,
        status: COMPLETE,
      ).length;
    }
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error(
          'Ditto not initialized for countTransactionsReportPagingWindow',
        );
        return 0;
      }
      final prepared = _transactionsReportPagingWhere(
        startDate: startDate,
        endDate: endDate,
        branchId: branchId,
      );
      final query =
          'SELECT COUNT(*) AS c FROM transactions WHERE ${prepared.clause}';
      final queryResult = await ditto.store.execute(
        query,
        arguments: prepared.arguments,
      );
      if (queryResult.items.isEmpty) return 0;
      final row = Map<String, dynamic>.from(queryResult.items.first.value);
      final raw = row['c'] ?? row['C'];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw.toString()) ?? 0;
    } catch (e, s) {
      talker.error('countTransactionsReportPagingWindow: $e', s);
      return 0;
    }
  }

  /// Item-exchange returns already made against [originalTransactionId]
  /// (see `isExchangeReturn`). Plain refunds of the sale are not included.
  ///
  /// Throws when the lookup cannot run: callers guard against crediting the
  /// same items twice, so "unknown" must never read as "no exchanges".
  Future<List<ITransaction>> exchangeReturnsForSale({
    required String originalTransactionId,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized for exchangeReturnsForSale');
    }
    final result = await ditto.store.execute(
      'SELECT * FROM transactions WHERE originalTransactionId = :id',
      arguments: {'id': originalTransactionId},
    );
    return [
      for (final item in result.items)
        _convertFromDittoDocument(Map<String, dynamic>.from(item.value)),
    ].where(isExchangeReturn).toList();
  }

  /// Both transactions of one item exchange (its return and its new sale),
  /// whatever their status, including a sale still in its draft status.
  Future<List<ITransaction>> exchangeLegs({required String exchangeId}) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      throw StateError('Ditto not initialized for exchangeLegs');
    }
    final result = await ditto.store.execute(
      'SELECT * FROM transactions WHERE exchangeId = :id',
      arguments: {'id': exchangeId},
    );
    return [
      for (final item in result.items)
        _convertFromDittoDocument(Map<String, dynamic>.from(item.value)),
    ];
  }

  Future<List<ITransaction>> pageTransactionsReportPagingWindow({
    required DateTime startDate,
    required DateTime endDate,
    required String branchId,
    required bool forceRealData,
    required int limit,
    required int offset,
  }) async {
    if (!forceRealData) {
      final all = DummyTransactionGenerator.generateDummyTransactions(
        count: 100,
        branchId: branchId,
        status: COMPLETE,
      );
      final safeOffset = offset.clamp(0, all.length);
      final safeLimit = limit.clamp(0, all.length - safeOffset);
      return all.sublist(safeOffset, safeOffset + safeLimit);
    }
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error(
          'Ditto not initialized for pageTransactionsReportPagingWindow',
        );
        return [];
      }
      final prepared = _transactionsReportPagingWhere(
        startDate: startDate,
        endDate: endDate,
        branchId: branchId,
      );
      final safeLimit = limit.clamp(0, 10000);
      final safeOffset = offset.clamp(0, 1 << 30);
      final query =
          'SELECT * FROM transactions WHERE ${prepared.clause} ORDER BY createdAt DESC LIMIT $safeLimit OFFSET $safeOffset';

      talker.info('Capella Ditto Query (transactions report paging): $query');

      final queryResult = await ditto.store.execute(
        query,
        arguments: prepared.arguments,
      );
      final list = <ITransaction>[];
      for (final item in queryResult.items) {
        try {
          final transactionData = Map<String, dynamic>.from(item.value);
          list.add(_convertFromDittoDocument(transactionData));
        } catch (e) {
          talker.error('Error converting transaction: $e');
        }
      }
      return list;
    } catch (e, stackTrace) {
      talker.error('pageTransactionsReportPagingWindow: $e', stackTrace);
      return [];
    }
  }

  /// Completed POS sales stamped with [shiftId] for the open shift.
  ///
  /// Does not fall back to a time window — an old open shift would otherwise
  /// pull lifetime sales for the agent.
  Future<List<ITransaction>> listSalesForOpenShift({
    required String shiftId,
    required String agentId,
    required String branchId,
  }) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) return [];

      final query =
          'SELECT * FROM transactions WHERE '
          'shiftId = :shiftId AND agentId = :agentId AND branchId = :branchId '
          'AND status = :statusComplete AND subTotal > 0 '
          'AND transactionType != :adjustmentType '
          'ORDER BY createdAt DESC';
      final queryResult = await ditto.store.execute(
        query,
        arguments: {
          'shiftId': shiftId,
          'agentId': agentId,
          'branchId': branchId,
          'statusComplete': COMPLETE,
          'adjustmentType': 'Adjustment',
        },
      );

      final list = <ITransaction>[];
      for (final item in queryResult.items) {
        try {
          final transactionData = Map<String, dynamic>.from(item.value);
          list.add(_convertFromDittoDocument(transactionData));
        } catch (e) {
          talker.error('listSalesForOpenShift convert: $e');
        }
      }
      return list;
    } catch (e, stackTrace) {
      talker.error('listSalesForOpenShift: $e', stackTrace);
      return [];
    }
  }

  @override
  FutureOr<void> deletePaymentRecords({required String transactionId}) async {
    try {
      final ditto = dittoService.dittoInstance;
      if (ditto == null) {
        talker.error('Ditto not initialized for deletePaymentRecords');
        return;
      }

      ensureTransactionPaymentRecordsSyncSubscription(ditto);

      await ditto.store.execute(
        'DELETE FROM transaction_payment_records WHERE transactionId = :transactionId',
        arguments: {'transactionId': transactionId},
      );

      talker.info('Deleted payment records for transaction $transactionId');
    } catch (e, s) {
      talker.error('Error deleting payment records: $e', s);
    }
  }

  @override
  Stream<ITransaction> pendingTransaction({
    String? branchId,
    required String transactionType,
    required bool isExpense,
    bool forceRealData = true,
  }) {
    // If not forcing real data, use dummy generator
    if (!forceRealData) {
      return Stream.value(
        DummyTransactionGenerator.generateDummyTransactions(
          count: 1,
          branchId: branchId ?? "1",
          status: PENDING,
          transactionType: transactionType,
        ).first,
      );
    }

    try {
      final controller = StreamController<ITransaction>.broadcast();
      final observerSlot = <dynamic>[null];

      controller.onCancel = () {
        unawaited(cancelDittoStoreObserver(observerSlot[0]));
        if (!controller.isClosed) {
          controller.close();
        }
      };

      unawaited(() async {
        try {
          var ditto = dittoHandle;
          var dittoWaitAttempts = 0;
          while (ditto == null &&
              dittoWaitAttempts < 150 &&
              !controller.isClosed) {
            await Future.delayed(const Duration(milliseconds: 100));
            ditto = dittoHandle;
            dittoWaitAttempts++;
          }
          if (ditto == null) {
            talker.error(
              'Ditto not initialized for pendingTransaction after wait',
            );
            if (!controller.isClosed) await controller.close();
            return;
          }
          final activeDitto = ditto;

          final saleDeviceId = await resolveSaleDeviceId();
          final agentId = ProxyService.box.getUserId();
          final Map<String, dynamic> arguments = {
            'branchId': branchId,
            'status': PENDING,
            'transactionType': transactionType,
            'isExpense': isExpense,
            'deviceId': saleDeviceId,
          };

          String query =
              "SELECT * FROM transactions WHERE branchId = :branchId AND status = :status AND transactionType = :transactionType AND isExpense = :isExpense AND deviceId = :deviceId";

          if (agentId != null) {
            query += " AND agentId = :agentId";
            arguments['agentId'] = agentId;
          }

          query += " ORDER BY lastTouched DESC";

          // Before the observer registers, so a resumed ticket left PENDING by
          // a closed session goes back to the Tickets list instead of
          // competing (and losing) to be "the cart".
          if (!isExpense &&
              branchId != null &&
              branchId.isNotEmpty &&
              _isPosCartTransactionType(transactionType)) {
            await reparkOrphanedResumedTickets(
              branchId: branchId,
              deviceId: saleDeviceId,
            );
          }

          // Both sync subscriptions wait for the POS to paint: each is a
          // synchronous FFI call that can block the UI isolate for seconds,
          // and the cart's local rows do not need them.
          final preparedPending = prepareDqlSyncSubscription(query, arguments);
          registerSyncSubscriptionAfterFirstPaint(
            activeDitto,
            preparedPending.dql,
            arguments: preparedPending.arguments,
            label: 'pendingTransaction',
          );

          // Device-scoped PENDING sync alone never pulls PARKED tickets minted
          // on another machine (different deviceId + status). Register the
          // branch-wide transactions subscription while POS is open so peer
          // parks replicate into this store and ticketsStream can see them.
          final preparedBranch = prepareDqlSyncSubscription(
            'SELECT * FROM transactions WHERE branchId = :branchId',
            {'branchId': branchId},
          );
          registerSyncSubscriptionAfterFirstPaint(
            activeDitto,
            preparedBranch.dql,
            arguments: preparedBranch.arguments,
            label: 'pendingTransaction (branch-wide)',
          );

          /// When the active cart row is completed (or otherwise leaves this
          /// query), Ditto delivers an empty [queryResult]. Ensure a new pending
          /// row under [_ensureNextPendingCartIfNeeded] (same lock as
          /// [updateTransaction]) so the next observer callback emits it.
          ITransaction? lastEmitted;

          void emitPendingFromRow(Map<String, dynamic> data) {
            if (controller.isClosed || !_dittoRowStatusIsPending(data)) return;
            final tx = _convertFromDittoDocument(data);
            lastEmitted = tx;
            controller.add(tx);
          }

          Future<void> ensureInitialPendingEmit() async {
            if (controller.isClosed || branchId == null || branchId.isEmpty) {
              return;
            }
            final snapshot = await activeDitto.store.execute(
              query,
              arguments: arguments,
            );
            if (snapshot.items.isNotEmpty) {
              final data = Map<String, dynamic>.from(
                snapshot.items.first.value,
              );
              if (_dittoRowStatusIsPending(data)) {
                emitPendingFromRow(data);
                return;
              }
              talker.warning(
                'pendingTransaction: initial snapshot not pending '
                '(status=${data['status']}); ensuring next cart',
              );
            }
            await _ensureNextPendingCartIfNeeded(
              branchId: branchId,
              transactionType: transactionType,
              isExpense: isExpense,
            );
            final after = await activeDitto.store.execute(
              query,
              arguments: arguments,
            );
            if (after.items.isNotEmpty) {
              emitPendingFromRow(
                Map<String, dynamic>.from(after.items.first.value),
              );
            }
          }

          /// [ensureInitialPendingEmit], retried. A stream that joins the
          /// shared observer below gets no initial result, so one failed read
          /// (Ditto busy, a store error) would leave checkout without a cart
          /// until the next matching write. After [_pendingSeedAttempts] it
          /// returns, and the caller falls back to [manageTransaction] as it
          /// does when the read finds nothing.
          Future<void> seedInitialPending() async {
            for (var attempt = 1; ; attempt++) {
              try {
                await ensureInitialPendingEmit();
                return;
              } catch (e, s) {
                talker.warning(
                  'pendingTransaction initial snapshot failed '
                  '(attempt $attempt of $_pendingSeedAttempts): $e',
                  s,
                );
                if (attempt >= _pendingSeedAttempts) return;
              }
              await Future<void>.delayed(_pendingSeedRetryDelay * attempt);
              // Cancelled, or the shared observer delivered the cart meanwhile.
              if (controller.isClosed || lastEmitted != null) return;
            }
          }

          // Cancelled during the awaits above: attaching now would keep the
          // shared observer alive for a stream nobody can cancel any more.
          if (controller.isClosed) return;

          // Shared, not registered per stream: every rebuild of
          // pendingTransactionStreamProvider (each sale, resume, customer
          // change...) used to register a new observer, a synchronous FFI
          // call that blocked Windows tills for 60-120 s while Ditto was busy.
          // A rebuild now rejoins the one already registered, and
          // [seedInitialPending] below seeds this stream, since a joiner
          // gets no initial result. It stays registered for a while
          // after the POS closes, so going back to it costs nothing either.
          observerSlot[0] = sharedStoreObservers.register(
            ditto: activeDitto,
            name: 'pendingTransaction',
            collection: 'transactions',
            query: query,
            arguments: arguments,
            linger: _posObserverLinger,
            onChange: (QueryResult queryResult) {
              if (controller.isClosed) return;

              if (queryResult.items.isNotEmpty) {
                final data = Map<String, dynamic>.from(
                  queryResult.items.first.value,
                );
                if (!_dittoRowStatusIsPending(data)) {
                  talker.warning(
                    'pendingTransaction: observer row not pending '
                    '(status=${data['status']}); skipping emit',
                  );
                  return;
                }
                final tx = _convertFromDittoDocument(data);
                lastEmitted = tx;
                controller.add(tx);
                return;
              }

              if (lastEmitted == null || branchId == null || branchId.isEmpty) {
                return;
              }

              final vanishedId = lastEmitted!.id;
              lastEmitted = null;
              unawaited(() async {
                try {
                  // An empty result is not proof the cart is gone. Replication
                  // can drop this query to zero rows for a moment (a session
                  // rebase/NACK is enough) while the row is perfectly fine.
                  // Minting here is destructive: the new row carries a fresh
                  // lastTouched, wins this query's ORDER BY, and becomes "the
                  // cart" — orphaning every line already added to the old id.
                  // So settle first and look again before creating anything.
                  await Future<void>.delayed(
                    const Duration(milliseconds: _pendingCartEmptySettleMs),
                  );
                  if (controller.isClosed) return;

                  final recheck = await activeDitto.store.execute(
                    query,
                    arguments: arguments,
                  );
                  if (recheck.items.isNotEmpty) {
                    final data = Map<String, dynamic>.from(
                      recheck.items.first.value,
                    );
                    if (_dittoRowStatusIsPending(data)) {
                      talker.info(
                        'pendingTransaction: empty result was transient '
                        '(cart $vanishedId); re-emitting instead of minting a '
                        'second pending row',
                      );
                      emitPendingFromRow(data);
                      return;
                    }
                  }

                  talker.info(
                    'pendingTransaction: query still empty after '
                    '${_pendingCartEmptySettleMs}ms (cart $vanishedId really '
                    'left); ensuring next pending transaction '
                    '(branch=$branchId)',
                  );
                  await _ensureNextPendingCartIfNeeded(
                    branchId: branchId,
                    transactionType: transactionType,
                    isExpense: isExpense,
                  );
                } catch (e, s) {
                  talker.error(
                    'Error ensuring next pending transaction after cart cleared: $e',
                    s,
                  );
                }
              }());
            },
          );

          if (branchId != null && branchId.isNotEmpty) {
            try {
              await seedInitialPending();
              if (lastEmitted == null && !controller.isClosed) {
                final txn = await manageTransaction(
                  transactionType: transactionType,
                  isExpense: isExpense,
                  branchId: branchId,
                  status: PENDING,
                );
                if (txn != null && !controller.isClosed) {
                  lastEmitted = txn;
                  controller.add(txn);
                }
              }
            } catch (e, s) {
              talker.warning(
                'pendingTransaction initial snapshot failed: $e',
                s,
              );
            }
          }
        } catch (e, s) {
          talker.error('Error in pendingTransaction stream: $e', s);
          if (!controller.isClosed) await controller.close();
        }
      }());

      return controller.stream;
    } catch (e, s) {
      talker.error('Error in pendingTransaction stream: $e', s);
      return Stream.empty();
    }
  }

  @override
  Future<void> mergeTransactions({
    required ITransaction from,
    required ITransaction to,
  }) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) {
      talker.error('Ditto not initialized for mergeTransactions');
      return;
    }

    if (from.id == to.id) return;

    try {
      // Move items
      await ditto.store.execute(
        'UPDATE transaction_items SET transactionId = :toId WHERE transactionId = :fromId',
        arguments: {'toId': to.id, 'fromId': from.id},
      );
      // Lines just moved carts: both the cart that lost them and the one that
      // gained them are stale in the add path's cache.
      cartLineDocCache.forget(from.id);
      cartLineDocCache.forget(to.id);

      // Move payment records
      await ditto.store.execute(
        'UPDATE transaction_payment_records SET transactionId = :toId WHERE transactionId = :fromId',
        arguments: {'toId': to.id, 'fromId': from.id},
      );

      // Recalculate subTotal and cashReceived for 'to'
      final totalPaid = await getTotalPaidForTransaction(
        transactionId: to.id,
        branchId: to.branchId!,
      );

      // Sum the two sides' already-known-correct totals instead of re-summing
      // transaction_items straight from Ditto: a cart +/- flush is debounced
      // (see TransactionItemTable._scheduleLineQtyFlush), so right after a
      // qty tap the moved-in items may not have landed in Ditto yet and a
      // fresh SELECT would silently merge in the stale pre-tap quantity.
      // [from.subTotal] is the live sale total the operator just saw on
      // screen (set by the park-dialog caller before this merge runs).
      final newSubTotal = (to.subTotal ?? 0.0) + (from.subTotal ?? 0.0);

      await updateTransaction(
        transaction: to,
        subTotal: newSubTotal,
        cashReceived: totalPaid,
        updatedAt: DateTime.now(),
        lastTouched: DateTime.now(),
      );

      // Delete 'from'
      await deleteTransaction(transaction: from);
      talker.info('Merged transaction ${from.id} into ${to.id}');
    } catch (e, s) {
      talker.error('Error in Capella mergeTransactions: $e', s);
      rethrow;
    }
  }

  Map<String, dynamic> _transactionToMap(ITransaction transaction) {
    return {
      '_id': transaction.id,
      'id': transaction.id,
      'reference': transaction.reference,
      'categoryId': transaction.categoryId,
      'transactionNumber': transaction.transactionNumber,
      'branchId': transaction.branchId,
      'status': transaction.status,
      'transactionType': transaction.transactionType,
      'subTotal': transaction.subTotal,
      'paymentType': transaction.paymentType,
      'cashReceived': transaction.cashReceived,
      'customerChangeDue': transaction.customerChangeDue,
      'createdAt': transaction.createdAt?.toIso8601String(),
      'receiptType': transaction.receiptType,
      'updatedAt': transaction.updatedAt?.toIso8601String(),
      'customerId': transaction.customerId,
      'customerType': transaction.customerType,
      'note': transaction.note,
      'lastTouched': transaction.lastTouched?.toIso8601String(),
      'supplierId': transaction.supplierId,
      'ebmSynced': transaction.ebmSynced,
      'isIncome': transaction.isIncome,
      'isExpense': transaction.isExpense,
      'isRefunded': transaction.isRefunded,
      'refundedAmount': transaction.refundedAmount,
      'refundReason': transaction.refundReason,
      'refundMethod': transaction.refundMethod,
      'customerName': transaction.customerName,
      'customerTin': transaction.customerTin,
      'remark': transaction.remark,
      'customerBhfId': transaction.customerBhfId,
      'sarTyCd': transaction.sarTyCd,
      'receiptNumber': transaction.receiptNumber,
      'totalReceiptNumber': transaction.totalReceiptNumber,
      'invoiceNumber': transaction.invoiceNumber,
      'isDigitalReceiptGenerated': transaction.isDigitalReceiptGenerated,
      'receiptPrinted': transaction.receiptPrinted,
      'receiptFileName': transaction.receiptFileName,
      'currentSaleCustomerPhoneNumber':
          transaction.currentSaleCustomerPhoneNumber,
      'sarNo': transaction.sarNo,
      'orgSarNo': transaction.orgSarNo,
      'shiftId': transaction.shiftId,
      'isLoan': transaction.isLoan,
      'dueDate': transaction.dueDate?.toIso8601String(),
      'isAutoBilled': transaction.isAutoBilled,
      'nextBillingDate': transaction.nextBillingDate?.toIso8601String(),
      'billingFrequency': transaction.billingFrequency,
      'billingAmount': transaction.billingAmount,
      'totalInstallments': transaction.totalInstallments,
      'paidInstallments': transaction.paidInstallments,
      'lastBilledDate': transaction.lastBilledDate?.toIso8601String(),
      'originalLoanAmount': transaction.originalLoanAmount,
      'remainingBalance': transaction.remainingBalance,
      'lastPaymentDate': transaction.lastPaymentDate?.toIso8601String(),
      'lastPaymentAmount': transaction.lastPaymentAmount,
      'originalTransactionId': transaction.originalTransactionId,
      'isOriginalTransaction': transaction.isOriginalTransaction,
      // Only exchange legs carry it; other sales' documents stay as they were.
      if (transaction.exchangeId != null) 'exchangeId': transaction.exchangeId,
      // Only TIN sales signed after it existed carry it.
      if (transaction.purchaseCodeSkipped != null)
        'purchaseCodeSkipped': transaction.purchaseCodeSkipped,
      'taxAmount': transaction.taxAmount,
      'numberOfItems': transaction.numberOfItems,
      'discountAmount': transaction.discountAmount,
      'customerPhone': transaction.customerPhone,
      'agentId': transaction.agentId,
      'ticketName': transaction.ticketName,
      'deviceId': transaction.deviceId,
    };
  }
}
