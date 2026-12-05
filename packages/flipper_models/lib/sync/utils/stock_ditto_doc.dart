import 'dart:async';

import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:supabase_models/brick/models/stock.model.dart';

/// A `stocks` Ditto document as a [Stock].
Stock stockFromDittoDocument(Map<String, dynamic> data) {
  DateTime? lastTouched;
  if (data['lastTouched'] != null) {
    if (data['lastTouched'] is String) {
      lastTouched = DateTime.parse(data['lastTouched']);
    } else {
      lastTouched = data['lastTouched'];
    }
  }

  final registerQty = parseLooseDouble(data['currentStock']);
  final milli = parseStockMilli(data[stockCurrentStockMilliField]);
  // New clients: prefer CRDT milli when present so UI matches concurrent deducts.
  final qtyFromMilli = milli != null ? fromMilli(milli) : null;
  final currentStock = qtyFromMilli ?? registerQty;
  final rsdRegister = parseLooseDouble(data['rsdQty']);
  final rsdQty = qtyFromMilli ?? rsdRegister;

  return Stock(
    id: data['_id'] ?? data['id'],
    tin: data['tin'],
    bhfId: data['bhfId'],
    branchId: data['branchId'],
    currentStock: currentStock,
    lowStock: parseLooseDouble(data['lowStock']),
    canTrackingStock: data['canTrackingStock'],
    showLowStockAlert: data['showLowStockAlert'],
    active: data['active'],
    value: parseLooseDouble(data['value']),
    rsdQty: rsdQty,
    lastTouched: lastTouched,
    ebmSynced: data['ebmSynced'],
    initialStock: parseLooseDouble(data['initialStock']),
  );
}

/// A number the mesh stored as num or String, else null.
double? parseLooseDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

/// A branch's name from the local Ditto store only, or null.
///
/// Used on the Send path of a stock request, which must never wait on the
/// network: another business's branch is simply absent here, and a slow or
/// failing read gives up after [limit] with null.
Future<String?> localBranchName(
  dynamic ditto,
  String branchId, {
  Duration limit = const Duration(milliseconds: 500),
}) async {
  try {
    final result = await ditto.store
        .execute(
          'SELECT name FROM branches WHERE id = :id LIMIT 1',
          arguments: {'id': branchId},
        )
        .timeout(limit);
    if (result.items.isEmpty) return null;
    final name = (result.items.first.value as Map)['name'];
    return name is String && name.trim().isNotEmpty ? name : null;
  } catch (_) {
    return null;
  }
}
