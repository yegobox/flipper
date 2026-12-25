import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// RRA item types ([Variant.itemTyCd]) production deals with.
const String kRawMaterialItemType = '1';
const String kFinishedProductItemType = '2';

/// A product's recipe line: [variant] and how much goes into one unit made.
typedef RecipeLine = ({Variant variant, double qtyPerUnit});

/// What the work order form reads: finished products to make, the raw
/// materials to make them from, recipes and stock on hand.
class WorkOrderCatalog {
  const WorkOrderCatalog({
    required DatabaseSyncInterface Function() db,
    required String? Function() branchId,
    required String? Function() businessId,
  }) : _db = db,
       _branchId = branchId,
       _businessId = businessId;

  // Resolved per call: the session's branch can change while the app runs.
  final DatabaseSyncInterface Function() _db;
  final String? Function() _branchId;
  final String? Function() _businessId;

  Future<List<Variant>> searchProducts(String search) =>
      _search(search, kFinishedProductItemType);

  Future<List<Variant>> searchMaterials(String search) =>
      _search(search, kRawMaterialItemType);

  Future<List<Variant>> _search(String search, String itemTyCd) async {
    final name = search.trim().toLowerCase();
    final branchId = _branchId();
    if (name.isEmpty || branchId == null) return const [];
    final page = await _db().variants(
      name: name,
      fetchRemote: true,
      branchId: branchId,
      page: 0,
      itemsPerPage: 50,
      itemTyCd: itemTyCd,
    );
    return page.variants.cast<Variant>().toList();
  }

  Future<Variant?> variant(String id) => _db().getVariant(id: id);

  /// The recipe of a combo made in production; empty for any other product.
  ///
  /// A component this device has no item for is still listed, as "Unknown":
  /// left out, the order would be saved without it and its stock never move.
  Future<List<RecipeLine>> recipe(Variant product) async {
    final productId = product.productId;
    final branchId = _branchId();
    final businessId = _businessId();
    if (productId == null ||
        productId.isEmpty ||
        branchId == null ||
        businessId == null) {
      return const [];
    }
    final db = _db();
    final parent = await db.getProduct(
      id: productId,
      branchId: branchId,
      businessId: businessId,
    );
    if (parent?.isComposite != true) return const [];

    // A component listed twice is one material with the summed quantity.
    final perUnit = <String, double>{};
    for (final c in await db.composites(productId: productId)) {
      final id = c.variantId;
      if (id == null || id.isEmpty) continue;
      perUnit[id] = (perUnit[id] ?? 0) + ((c.qty ?? 0) > 0 ? c.qty! : 1.0);
    }
    if (perUnit.isEmpty) return const [];
    final variants = await db.batchGetVariantsByIds(perUnit.keys.toList());
    return [
      for (final MapEntry(key: id, value: qty) in perUnit.entries)
        (
          variant:
              variants[id] ??
              Variant(
                id: id,
                name: FlipperL10n.current.itemsTypeUnknown,
                branchId: branchId,
              ),
          qtyPerUnit: qty,
        ),
    ];
  }

  /// Stock on hand by variant id. Services and items without a stock record
  /// are left out: there is nothing to run short of.
  Future<Map<String, double>> onHand(Iterable<Variant> variants) async {
    final stockIds = <String, String>{
      for (final v in variants)
        if (v.itemTyCd != '3' && (v.stockId ?? '').isNotEmpty) v.id: v.stockId!,
    };
    if (stockIds.isEmpty) return const {};
    final stocks = await _db().batchGetStocksByIds(
      stockIds.values.toSet().toList(),
    );
    return {
      for (final MapEntry(key: variantId, value: stockId) in stockIds.entries)
        if (stocks[stockId] case final stock?)
          variantId: stock.currentStock ?? 0,
    };
  }
}

final workOrderCatalogProvider = Provider<WorkOrderCatalog>((ref) {
  final services = ref.watch(branchServicesProvider);
  return WorkOrderCatalog(
    db: () => services.strategy,
    branchId: () => services.box.getBranchId(),
    businessId: () => services.box.getBusinessId(),
  );
});
