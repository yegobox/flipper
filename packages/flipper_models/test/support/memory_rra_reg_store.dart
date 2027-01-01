import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:supabase_models/brick/models/variant.model.dart';

/// In-memory [RraRegStateStore]: one map per variant, like the Ditto
/// document's registration fields. Writes land in [order] (shared with a
/// RecordingTaxApi to check what was stored before a call went out).
class MemoryRraRegStore implements RraRegStateStore {
  MemoryRraRegStore([List<String>? order]) : order = order ?? [];

  final List<String> order;
  final Map<String, Map<String, Object?>> docs = {};
  final List<(String, Map<String, Object?>)> writes = [];
  int reads = 0;
  double netSold = 0;
  int netSoldCalls = 0;

  /// Seeds a variant's document.
  void seed(String id, Map<String, Object?> doc) => docs[id] = {...doc};

  String? state(String id) => docs[id]?['rraRegState'] as String?;
  double? openingQty(String id) => docs[id]?['rraOpeningQty'] as double?;
  int? sarNo(String id) => docs[id]?['rraSarNo'] as int?;

  @override
  Future<RraRegSnapshot?> read(String variantId) async {
    reads++;
    final doc = docs[variantId];
    return doc == null ? null : RraRegSnapshot.fromDoc({...doc});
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
    final values = <String, Object?>{
      'rraRegState': ?state,
      'rraOpeningQty': ?openingQty,
      'rraSarNo': ?sarNo,
      'ebmSynced': ?ebmSynced,
      'stockSynchronized': ?stockSynchronized,
    };
    writes.add((variantId, values));
    for (final key in values.keys) {
      order.add('write:$key');
    }
    (docs[variantId] ??= {}).addAll(values);
  }

  @override
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  }) async => const [];

  @override
  Future<double> netSignedSoldQty(String variantId) async {
    netSoldCalls++;
    return netSold;
  }
}
