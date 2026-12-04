import 'package:ditto_live/ditto_live.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flipper_models/models/subscription_plan.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';

import 'ditto_core_mixin.dart';

import 'package:supabase_models/sync/shared_sync_subscriptions.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';

mixin PlanMixin on DittoCore {
  /// [dittoInstance], untyped: this mixin only calls its `sync` and `store`.
  /// `Ditto` is a final class a unit test cannot stand in for, so tests
  /// override this with an in-memory store.
  dynamic get dittoHandle => dittoInstance;

  /// Registered [businessId]s for which we already installed a
  /// [Sync.registerSubscription] for the `plans` collection.
  static final Set<String> _planReplicationSubscriptions = {};

  /// Registered plan ids for `addons` replication.
  static final Set<String> _addonReplicationSubscriptions = {};

  static const String _planQuery =
      'SELECT * FROM plans WHERE businessId = :businessId';

  static const String _addonQuery =
      'SELECT * FROM addons WHERE planId = :planId';

  /// Ensures Ditto **replicates** matching `plans` documents from the mesh /
  /// Big Peer. Without this, [Store.execute] only sees whatever is already
  /// local and never pulls online updates (see Ditto `Store.execute` docs).
  ///
  /// Returns `true` the first time we register for this [businessId].
  bool _ensurePlanReplicationSubscription(String businessId) {
    final ditto = dittoHandle;
    if (ditto == null) return false;
    if (_planReplicationSubscriptions.contains(businessId)) return false;
    final prepared = prepareDqlSyncSubscription(_planQuery, {
      'businessId': businessId,
    });
    SharedSyncSubscriptions.register(
      ditto,
      prepared.dql,
      arguments: prepared.arguments,
    );
    _planReplicationSubscriptions.add(businessId);
    return true;
  }

  /// Returns `true` the first time we register for this [planId].
  bool _ensureAddonReplicationSubscription(String planId) {
    final ditto = dittoHandle;
    if (ditto == null) return false;
    if (_addonReplicationSubscriptions.contains(planId)) return false;
    final prepared = prepareDqlSyncSubscription(_addonQuery, {
      'planId': planId,
    });
    SharedSyncSubscriptions.register(
      ditto,
      prepared.dql,
      arguments: prepared.arguments,
    );
    _addonReplicationSubscriptions.add(planId);
    return true;
  }

  /// [result] is a Ditto `QueryResult` (untyped: see [dittoHandle]).
  List<Map<String, dynamic>> _mapsFromQueryResult(dynamic result) {
    return [
      for (final item in result.items as Iterable)
        Map<String, dynamic>.from(item.value as Map),
    ];
  }

  /// [execDocs] then [observed], one per document id. A document that
  /// arrives during the catch-up and stays is in both; read twice, an addon
  /// was listed twice. A document without an id cannot be matched, so each
  /// one is kept.
  List<Map<String, dynamic>> _mergeDocs(
    List<Map<String, dynamic>> execDocs,
    List<Map<String, dynamic>>? observed,
  ) {
    final seen = <String>{};
    final merged = <Map<String, dynamic>>[];
    for (final doc in [...execDocs, ...?observed]) {
      final id = (doc['_id'] ?? doc['id'])?.toString();
      if (id != null && !seen.add(id)) continue;
      merged.add(doc);
    }
    return merged;
  }

  /// Get the payment plan for a business from Ditto.
  /// Returns server-synced plan data, available even when offline.
  /// Returns null if Ditto is not ready or no plan exists for the business.
  Future<Plan?> getPaymentPlanFromDitto(String businessId) async {
    final ditto = dittoHandle;
    if (ditto == null) {
      return handleNotInitializedAndReturn('getPaymentPlanFromDitto', null);
    }

    final args = {'businessId': businessId};

    try {
      final isNewReplicationSub = _ensurePlanReplicationSubscription(
        businessId,
      );

      List<Map<String, dynamic>> execDocs;
      List<Map<String, dynamic>>? observerSnapshot;

      if (isNewReplicationSub) {
        // First time for this business: observe while replication catches up
        // ([Store.execute] does not wait for sync — Ditto docs).
        final observer = registerTrackedObserver(
          ditto: ditto,
          name: 'paymentPlan',
          collection: 'plans',
          query: _planQuery,
          arguments: args,
          onChange: (result) {
            observerSnapshot = _mapsFromQueryResult(result);
          },
        );
        // The tracked observer drains its own `changes`.
        try {
          await Future.delayed(const Duration(milliseconds: 1200));
        } finally {
          await observer.cancel();
        }
      }

      final execResult = await ditto.store.execute(_planQuery, arguments: args);
      execDocs = _mapsFromQueryResult(execResult);

      final merged = _mergeDocs(execDocs, observerSnapshot);
      if (merged.isEmpty) return null;

      final doc = _selectCanonicalPlanDocument(merged);
      final planId = (doc['_id'] ?? doc['id'])?.toString();
      List<PlanAddon> addons = const [];
      if (planId != null && planId.isNotEmpty) {
        addons = await _addonsForPlanFromDitto(planId);
      }
      return _planFromDittoDocument(doc, addons: addons);
    } catch (e) {
      debugPrint('❌ Error getting payment plan from Ditto: $e');
      return null;
    }
  }

  Future<List<PlanAddon>> _addonsForPlanFromDitto(String planId) async {
    final ditto = dittoHandle;
    if (ditto == null) return const [];

    final args = {'planId': planId};
    try {
      final isNew = _ensureAddonReplicationSubscription(planId);
      List<Map<String, dynamic>>? observerSnapshot;

      if (isNew) {
        final observer = registerTrackedObserver(
          ditto: ditto,
          name: 'planAddons',
          collection: 'addons',
          query: _addonQuery,
          arguments: args,
          onChange: (result) {
            observerSnapshot = _mapsFromQueryResult(result);
          },
        );
        // The tracked observer drains its own `changes`.
        try {
          await Future.delayed(const Duration(milliseconds: 1200));
        } finally {
          await observer.cancel();
        }
      }

      final execResult = await ditto.store.execute(
        _addonQuery,
        arguments: args,
      );
      final execDocs = _mapsFromQueryResult(execResult);
      final merged = _mergeDocs(execDocs, observerSnapshot);

      return merged.map(PlanAddon.fromDittoDocument).toList(growable: false);
    } catch (e) {
      debugPrint('❌ Error getting plan addons from Ditto: $e');
      return const [];
    }
  }

  /// When Ditto has more than one `plans` row per [businessId] (e.g. stale
  /// duplicates), `SELECT` order is undefined. Pick the row that represents the
  /// current subscription: latest [nextBillingDate], then latest update time.
  Map<String, dynamic> _selectCanonicalPlanDocument(
    List<Map<String, dynamic>> docs,
  ) {
    if (docs.length == 1) return docs.single;

    final sorted = List<Map<String, dynamic>>.from(docs)
      ..sort(_comparePlanDocumentsForCanonical);

    final chosen = sorted.first;
    debugPrint(
      '⚠️ getPaymentPlanFromDitto: ${docs.length} plan documents for same '
      'business; selected canonical row with payment status '
      '${chosen['paymentStatus'] ?? chosen['payment_status'] ?? 'unknown'} '
      'and nextBillingDate ${chosen['nextBillingDate'] ?? chosen['next_billing_date'] ?? 'unknown'}',
    );
    return chosen;
  }

  bool _isPlanPaymentComplete(Map<String, dynamic> doc) {
    final paymentStatus = (doc['paymentStatus'] ?? doc['payment_status'])
        ?.toString()
        .trim()
        .toUpperCase();
    final paymentCompletedByUser =
        doc['paymentCompletedByUser'] == true ||
        doc['payment_completed_by_user'] == true;
    final lastPaymentDate =
        _parseDateTime(doc['lastPaymentDate']) ??
        _parseDateTime(doc['last_payment_date']);

    return paymentCompletedByUser ||
        paymentStatus == 'COMPLETED' ||
        paymentStatus == 'PAID' ||
        lastPaymentDate != null;
  }

  int _comparePlanDocumentsForCanonical(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    final na =
        _parseDateTime(a['nextBillingDate']) ??
        _parseDateTime(a['next_billing_date']);
    final nb =
        _parseDateTime(b['nextBillingDate']) ??
        _parseDateTime(b['next_billing_date']);
    if (na != null && nb != null && na != nb) {
      return nb.compareTo(na);
    }
    if (na != null && nb == null) return -1;
    if (na == null && nb != null) return 1;

    final ua =
        _parseDateTime(a['updatedAt']) ??
        _parseDateTime(a['lastUpdated']) ??
        _parseDateTime(a['updated_at']) ??
        _parseDateTime(a['last_updated']);
    final ub =
        _parseDateTime(b['updatedAt']) ??
        _parseDateTime(b['lastUpdated']) ??
        _parseDateTime(b['updated_at']) ??
        _parseDateTime(b['last_updated']);
    if (ua != null && ub != null && ua != ub) {
      return ub.compareTo(ua);
    }
    if (ua != null && ub == null) return -1;
    if (ua == null && ub != null) return 1;

    final pa =
        _parseDateTime(a['lastPaymentDate']) ??
        _parseDateTime(a['last_payment_date']);
    final pb =
        _parseDateTime(b['lastPaymentDate']) ??
        _parseDateTime(b['last_payment_date']);
    if (pa != null && pb != null && pa != pb) {
      return pb.compareTo(pa);
    }

    // Payment completeness is the *last* word, not the first: a paid row from a
    // previous cycle must never outrank a newer unpaid one, or the device keeps
    // trusting a stale "paid" document. It only breaks ties between rows that
    // are otherwise equally recent.
    final aComplete = _isPlanPaymentComplete(a);
    final bComplete = _isPlanPaymentComplete(b);
    if (aComplete != bComplete) {
      return aComplete ? -1 : 1;
    }
    return 0;
  }

  Plan _planFromDittoDocument(
    Map<String, dynamic> document, {
    List<PlanAddon> addons = const [],
  }) {
    final idRaw = document['_id'] ?? document['id'];
    if (idRaw == null) throw ArgumentError('Plan document missing id');
    final id = idRaw.toString();

    return Plan(
      id: id,
      businessId: document['businessId']?.toString(),
      branchId: document['branchId']?.toString(),
      selectedPlan: document['selectedPlan']?.toString(),
      planTemplateId: document['planTemplateId']?.toString(),
      additionalDevices: (document['additionalDevices'] as num?)?.toInt(),
      isYearlyPlan: document['isYearlyPlan'] as bool?,
      totalPrice: (document['totalPrice'] as num?)?.toInt(),
      createdAt: _parseDateTime(document['createdAt']),
      paymentCompletedByUser: document['paymentCompletedByUser'] == true,
      rule: document['rule']?.toString(),
      paymentMethod: document['paymentMethod']?.toString(),
      nextBillingDate: _parseDateTime(document['nextBillingDate']),
      numberOfPayments: (document['numberOfPayments'] as num?)?.toInt(),
      addons: addons,
      phoneNumber: document['phoneNumber']?.toString(),
      externalId: document['externalId']?.toString(),
      paymentStatus: document['paymentStatus']?.toString(),
      lastProcessedAt: _parseDateTime(document['lastProcessedAt']),
      lastError: document['lastError']?.toString(),
      updatedAt: _parseDateTime(document['updatedAt']),
      lastUpdated: _parseDateTime(document['lastUpdated']),
      processingStatus: document['processingStatus']?.toString(),
      lastPaymentDate: _parseDateTime(document['lastPaymentDate']),
      monthsCovered: (document['monthsCovered'] as num?)?.toInt(),
      pricePerMonth: (document['pricePerMonth'] as num?)?.toInt(),
    );
  }

  DateTime? _parseDateTime(dynamic value) {
    if (value == null) return null;
    return DateTime.tryParse(value.toString());
  }
}
