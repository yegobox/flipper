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
