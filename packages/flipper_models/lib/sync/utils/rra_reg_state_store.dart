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

/// Where the opening stock-in (saveStockItems 06) stands, on the Ditto-only
/// `rraStockIn` field. data-connector keeps only Supabase columns, so this
/// never leaves the device mesh.
abstract final class RraStockIn {
  /// Sent under `rraSarNo` with no answer yet: RRA may have it, so it is
  /// sent again under the same SAR, never a new one.
  static const sending = 'sending';

  /// RRA answered 000: never sent again.
  static const accepted = 'accepted';

  /// Refused or never sent: the next try takes a new SAR.
  static const failed = 'failed';

  static const values = {sending, accepted, failed};
}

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
    this.stockIn,
    this.leaseBy,
    this.leaseUntil,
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
      stockIn: RraStockIn.values.contains(d['rraStockIn'])
          ? d['rraStockIn'] as String
          : null,
      leaseBy: d['rraLeaseBy']?.toString(),
      leaseUntil: DateTime.tryParse(d['rraLeaseUntil']?.toString() ?? ''),
    );
  }

  final String? state;
  final double? openingQty;
  final int? sarNo;
  final bool? stockSynchronized;
  final bool? ebmSynced;
  final String? itemCd;

  /// [RraStockIn] value, or null when no stock-in was tried under states.
  final String? stockIn;

  /// The till finishing this registration in the background, and until
  /// when. Ditto-only, like [stockIn].
  final String? leaseBy;
  final DateTime? leaseUntil;

  /// Another till is finishing it right now.
  bool leasedByOther(String me, DateTime now) =>
      leaseBy != null &&
      leaseBy != me &&
      leaseUntil != null &&
      leaseUntil!.isAfter(now);

  /// RRA has the item, its opening stock-in and its stock master.
  bool get isDone => state == RraRegState.done || ebmSynced == true;

  /// Registered before `rraRegState` existed and stopped after `saveItems`
  /// (the PostHog half-registered items). A product made through
  /// data-connector's Products API looks the same, so such an item only ever
  /// gets its stock master, never a second stock-in.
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

/// A registration checkpoint could not be read or stored. Registration stops
/// rather than guess: a missing SAR or state could send a second stock-in.
class RraCheckpointException implements Exception {
  RraCheckpointException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'RraCheckpointException: $message';
}

/// Reads and writes [RraRegSnapshot] fields on a variant's Ditto document.
abstract interface class RraRegStateStore {
  /// Null only when the variant has no document. Throws
  /// [RraCheckpointException] when the store cannot be read.
  Future<RraRegSnapshot?> read(String variantId);

  /// Sets only the keys that are not null. [tin] and [bhfId] are for a
  /// background run, which must not rewrite the whole document. Throws
  /// [RraCheckpointException] when nothing was stored, including when the
  /// variant has no document yet.
  Future<void> write(
    String variantId, {
    String? state,
    double? openingQty,
    int? sarNo,
    bool? ebmSynced,
    bool? stockSynchronized,
    String? stockIn,
    int? tin,
    String? bhfId,
    String? leaseBy,
    DateTime? leaseUntil,
  });

  /// Variants of [branchId] with a registration to finish: a `pending` or
  /// `itemSaved` state, or a legacy half-registered one touched since
  /// [legacyCutoff].
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  });
}

/// [RraRegStateStore] on the local Ditto store. The fields are Ditto-only and
/// only ever written here, with targeted UPDATEs, so a stale full-document
/// upsert can never clear them. With no Ditto every read is empty and every
/// write a no-op; a Ditto that fails throws [RraCheckpointException].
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
        'ebmSynced, itemCd, rraStockIn, rraLeaseBy, rraLeaseUntil '
        'FROM variants WHERE _id = :id',
        arguments: {'id': variantId},
      );
      if (result.items.isEmpty) return null;
      return RraRegSnapshot.fromDoc(
        Map<String, dynamic>.from(result.items.first.value),
      );
    } catch (e) {
      talker.warning('rra: could not read registration state: $e');
      throw RraCheckpointException(
        'could not read registration state',
        cause: e,
      );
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
    String? stockIn,
    int? tin,
    String? bhfId,
    String? leaseBy,
    DateTime? leaseUntil,
  }) async {
    final d = ditto;
    if (d == null) return;
    assert(state == null || RraRegState.values.contains(state));
    assert(stockIn == null || RraStockIn.values.contains(stockIn));
    final values = <String, Object>{
      'rraRegState': ?state,
      'rraOpeningQty': ?openingQty,
      'rraSarNo': ?sarNo,
      'ebmSynced': ?ebmSynced,
      'stockSynchronized': ?stockSynchronized,
      'rraStockIn': ?stockIn,
      'tin': ?tin,
      'bhfId': ?bhfId,
      'rraLeaseBy': ?leaseBy,
      'rraLeaseUntil': ?leaseUntil?.toUtc().toIso8601String(),
    };
    if (values.isEmpty) return;
    final set = values.keys.map((k) => '$k = :$k').join(', ');
    final QueryResult result;
    try {
      result = await d.store.execute(
        'UPDATE variants SET $set WHERE _id = :id',
        arguments: {...values, 'id': variantId},
      );
    } catch (e) {
      throw RraCheckpointException(
        'could not write registration state',
        cause: e,
      );
    }
    // An UPDATE of a document that is not there yet (the variant's own
    // upsert still on its way to Ditto) stores nothing and says nothing.
    if (result.mutatedDocumentIDs().isEmpty) {
      throw RraCheckpointException('variant $variantId has no document yet');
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
}
