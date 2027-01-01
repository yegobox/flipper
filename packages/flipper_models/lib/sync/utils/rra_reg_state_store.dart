import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:supabase_models/brick/models/variant.model.dart';

export 'package:supabase_models/brick/models/variant.model.dart'
    show RraRegState;

num? _num(Object? v) => v is num ? v : num.tryParse(v?.toString() ?? '');

bool? _bool(Object? v) => v is bool
    ? v
    : switch (v?.toString().toLowerCase()) {
        'true' => true,
        'false' => false,
        _ => null,
      };

/// How far a variant's RRA registration got, read straight from its Ditto
/// document. [Variant.fromJson] and `copyWith` drop `stockSynchronized`, so a
/// loaded [Variant] cannot answer this.
class RraRegSnapshot {
  const RraRegSnapshot({
    this.state,
    this.openingQty,
    this.sarNo,
    this.stockSynchronized,
    this.ebmSynced,
    this.itemCd,
  });

  factory RraRegSnapshot.fromDoc(Map<String, dynamic> d) {
    final state = d['rraRegState']?.toString();
    return RraRegSnapshot(
      state: RraRegState.values.contains(state) ? state : null,
      openingQty: _num(d['rraOpeningQty'])?.toDouble(),
      sarNo: _num(d['rraSarNo'])?.toInt(),
      stockSynchronized: _bool(d['stockSynchronized']),
      ebmSynced: _bool(d['ebmSynced']),
      itemCd: d['itemCd']?.toString(),
    );
  }

  final String? state;
  final double? openingQty;
  final int? sarNo;
  final bool? stockSynchronized;
  final bool? ebmSynced;
  final String? itemCd;

  /// RRA has the item, its opening stock-in and its stock master.
  bool get isDone => state == RraRegState.done || ebmSynced == true;

  /// Registered before `rraRegState` existed and stopped after `saveItems`
  /// (the PostHog half-registered items).
  bool get legacyHalfRegistered =>
      state == null &&
      ebmSynced != true &&
      stockSynchronized == false &&
      (itemCd?.trim().isNotEmpty ?? false);

  /// RRA accepted `saveItems`; only the stock steps are left.
  bool get itemSaved => state == RraRegState.itemSaved || legacyHalfRegistered;

  /// A registration that can still be finished: started (`pending`) or half
  /// done. A variant with no state that is not half-registered is never
  /// picked up in the background.
  bool get resumable => state == RraRegState.pending || itemSaved;
}

/// Reads and writes [RraRegSnapshot] fields on a variant's Ditto document.
abstract interface class RraRegStateStore {
  Future<RraRegSnapshot?> read(String variantId);

  /// Sets only the keys that are not null.
  Future<void> write(
    String variantId, {
    String? state,
    double? openingQty,
    int? sarNo,
    bool? ebmSynced,
    bool? stockSynchronized,
  });

  /// Variants of [branchId] with a registration to finish: a `pending` or
  /// `itemSaved` state, or a legacy half-registered one touched since
  /// [legacyCutoff].
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  });

  /// Net quantity RRA was told this variant sold: NS minus NR on signed
  /// receipts. Used only for a legacy item's opening stock-in.
  Future<double> netSignedSoldQty(String variantId);
}

/// [RraRegStateStore] on the local Ditto store. The fields are Ditto-only and
/// only ever written here, with targeted UPDATEs, so a stale full-document
/// upsert can never clear them. With no Ditto every read is empty and every
/// write a no-op.
class DittoRraRegStateStore implements RraRegStateStore {
  DittoRraRegStateStore(this.ditto);

  final Ditto? ditto;

  @override
  Future<RraRegSnapshot?> read(String variantId) async {
    final d = ditto;
    if (d == null) return null;
    try {
      final result = await d.store.execute(
        'SELECT rraRegState, rraOpeningQty, rraSarNo, stockSynchronized, '
        'ebmSynced, itemCd FROM variants WHERE _id = :id',
        arguments: {'id': variantId},
      );
      if (result.items.isEmpty) return null;
      return RraRegSnapshot.fromDoc(
        Map<String, dynamic>.from(result.items.first.value),
      );
    } catch (e) {
      talker.warning('rra: could not read registration state: $e');
      return null;
    }
  }

  @override
  Future<void> write(
    String variantId, {
    String? state,
    double? openingQty,
    int? sarNo,
    bool? ebmSynced,
    bool? stockSynchronized,
  }) async {
    final d = ditto;
    if (d == null) return;
    assert(state == null || RraRegState.values.contains(state));
    final values = <String, Object>{
      'rraRegState': ?state,
      'rraOpeningQty': ?openingQty,
      'rraSarNo': ?sarNo,
      'ebmSynced': ?ebmSynced,
      'stockSynchronized': ?stockSynchronized,
    };
    if (values.isEmpty) return;
    final set = values.keys.map((k) => '$k = :$k').join(', ');
    try {
      await d.store.execute(
        'UPDATE variants SET $set WHERE _id = :id',
        arguments: {...values, 'id': variantId},
      );
    } catch (e) {
      // Bookkeeping only: RRA's answer is what counts, so a failed write
      // never fails the registration itself.
      talker.warning('rra: could not write registration state: $e');
    }
  }

  @override
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  }) async {
    final d = ditto;
    if (d == null) return const [];
    final result = await d.store.execute(
      'SELECT * FROM variants WHERE branchId = :branchId '
      'AND (rraRegState IN :states '
      'OR (stockSynchronized = false AND lastTouched >= :cutoff)) '
      'LIMIT $limit',
      arguments: {
        'branchId': branchId,
        'states': [RraRegState.pending, RraRegState.itemSaved],
        'cutoff': legacyCutoff.toUtc().toIso8601String(),
      },
    );
    final out = <({Variant variant, RraRegSnapshot snap})>[];
    for (final item in result.items) {
      final doc = Map<String, dynamic>.from(item.value);
      final snap = RraRegSnapshot.fromDoc(doc);
      if (snap.isDone || !snap.resumable) continue;
      out.add((variant: Variant.fromJson(doc), snap: snap));
    }
    return out;
  }

  @override
  Future<double> netSignedSoldQty(String variantId) async {
    final d = ditto;
    if (d == null) return 0;
    final lines = await d.store.execute(
      'SELECT qty, transactionId FROM transaction_items '
      'WHERE variantId = :variantId',
      arguments: {'variantId': variantId},
    );
    final qtyByTransaction = <String, double>{};
    for (final item in lines.items) {
      final id = item.value['transactionId']?.toString();
      if (id == null || id.isEmpty) continue;
      qtyByTransaction[id] =
          (qtyByTransaction[id] ?? 0) +
          (_num(item.value['qty'])?.toDouble() ?? 0);
    }
    if (qtyByTransaction.isEmpty) return 0;
    final receipts = await d.store.execute(
      'SELECT _id, receiptType, invoiceNumber FROM transactions '
      'WHERE _id IN :ids',
      arguments: {'ids': qtyByTransaction.keys.toList()},
    );
    var net = 0.0;
    for (final item in receipts.items) {
      // Only a signed receipt reached RRA. A missing field is not NULL in
      // DQL, so this is checked here rather than with IS NOT NULL.
      if ((_num(item.value['invoiceNumber']) ?? 0) <= 0) continue;
      final qty = qtyByTransaction[item.value['_id']?.toString()] ?? 0;
      switch (item.value['receiptType']?.toString()) {
        case 'NS':
          net += qty;
        case 'NR':
          net -= qty;
      }
    }
    return net;
  }
}
