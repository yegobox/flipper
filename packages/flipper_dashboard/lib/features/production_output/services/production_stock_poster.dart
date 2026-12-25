import 'dart:math' as math;

import 'package:flipper_dashboard/manual_purchase/manual_purchase_stock_in.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/services/purchase_approval_deps.dart';
import 'package:flipper_models/sync/utils/combo_cost.dart';
import 'package:flipper_models/sync/utils/purchase_stock_rra.dart';
import 'package:flipper_services/constants.dart';
import 'package:meta/meta.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/models/work_order.model.dart';

/// What recording production output did to stock.
class ProductionStockResult {
  const ProductionStockResult({
    required this.stocked,
    this.rraMessage,
    this.absorbUnitCost,
  });

  /// Nothing moved: a composite or service product, or no quantity.
  static const skipped = ProductionStockResult(stocked: false);

  /// True when the finished goods were added to stock.
  final bool stocked;

  /// Set when reporting to RRA (EBM) failed, or the components could not be
  /// used up; the finished product is stocked either way.
  final String? rraMessage;

  /// For a product made without a recipe: the cost each unit is moved into
  /// stock at in Books (its supply price; see ProductionJournalPoster).
  /// Null when there is nothing to absorb.
  final double? absorbUnitCost;
}

/// Adds recorded production output to the finished product's stock and
/// reports it to RRA as incoming processing (`05`).
///
/// The order's raw materials ([WorkOrder.materials]) are used up with it:
/// `qtyPerUnit` of each per unit made, taken from their stock and reported as
/// outgoing processing (`14`). An order without materials (made before they
/// could be chosen) uses the recipe of a combo made in production (composite,
/// a finished product: itemTyCd 2) the same way. Selling the product later
/// takes from its own stock.
///
/// A combo sold as made (a service) moves nothing here: selling it takes its
/// components' stock (`expandComboLinesForStock`). Services hold no stock.
/// With neither materials nor a recipe, nothing is used up.
///
/// Throws when the product can't be found or can't be stocked, so the caller
/// can tell the user the output was saved but stock was not. Once the
/// product is stocked nothing throws: a failure to use up the components
/// ([componentsNotDeductedMessage]) or to report to RRA comes back as
/// [ProductionStockResult.rraMessage].
Future<ProductionStockResult> postProductionOutput({
  required WorkOrder workOrder,
  required double qty,
  required PurchaseApprovalDeps deps,
  @visibleForTesting Future<Ebm?> Function(String businessId)? resolveEbm,
  @visibleForTesting Future<Sar> Function(String branchId)? nextBranchSar,
}) async {
  if (qty <= 0) return ProductionStockResult.skipped;

  final capella = deps.capella;
  final variant = await capella.getVariant(id: workOrder.variantId);
  if (variant == null) {
    throw StateError(
      'Produced variant ${workOrder.variantId} not found; stock not updated',
    );
  }
  if (variant.itemTyCd == '3') return ProductionStockResult.skipped;

  final productId = variant.productId;
  // What the user chose for this order wins over the catalogue recipe, which
  // may have been edited (or adjusted for this order) since.
  var components = [
    for (final m in workOrder.materials)
      Composite(variantId: m.variantId, qty: m.qtyPerUnit),
  ];
  if (components.isEmpty && productId != null && productId.isNotEmpty) {
    final product = await capella.getProduct(
      id: productId,
      branchId: workOrder.branchId,
      businessId: workOrder.businessId,
    );
    if (product?.isComposite == true) {
      components = await capella.composites(productId: productId);
    }
  }
  final productName = workOrder.variantName ?? variant.name;

  // The product is stocked first: if that fails, no component has been
  // used up, so nothing is lost and re-recording can't take them twice.
  // RRA then sees the `05` before the matching `14`.
  final added = await addPurchasedStock(
    variant: variant,
    qty: qty,
    capella: capella,
  );

  final rra = await reportPurchaseStockInToRra(
    branchId: workOrder.branchId,
    businessId: workOrder.businessId,
    lines: [
      PurchaseStockInLine(
        variant: variant,
        qty: qty,
        onHandAfter: added.onHand,
        stockId: added.stockId,
      ),
    ],
    supplierName: 'Production',
    sarTyCd: StockInOutType.processingIn,
    remark: 'Production output: $productName',
    deps: deps,
    // This function's own test seams, passed through.
    // ignore: invalid_use_of_visible_for_testing_member
    resolveEbm: resolveEbm,
    // ignore: invalid_use_of_visible_for_testing_member
    nextBranchSar: nextBranchSar,
  );
  String? rraMessage = rra.succeeded ? null : rra.message;

  // The product is in stock now, so nothing below may throw: the output
  // would read as failed, and recording it again would stock it twice.
  var componentVariants = const <String, Variant>{};
  try {
    final componentIds = components
        .map((c) => c.variantId)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (componentIds.isNotEmpty) {
      componentVariants = await capella.batchGetVariantsByIds(componentIds);
    }

    final used = await _useUpComponents(
      components,
      componentVariants,
      qty: qty,
      capella: capella,
    );
    if (used.isNotEmpty) {
      final usedRra = await reportPurchaseStockInToRra(
        branchId: workOrder.branchId,
        businessId: workOrder.businessId,
        lines: used,
        supplierName: 'Production',
        sarTyCd: StockInOutType.processingOut,
        isStockIn: false,
        remark: 'Used in production: $productName',
        deps: deps,
        // This function's own test seams, passed through.
        // ignore: invalid_use_of_visible_for_testing_member
        resolveEbm: resolveEbm,
        // ignore: invalid_use_of_visible_for_testing_member
        nextBranchSar: nextBranchSar,
      );
      if (!usedRra.succeeded) rraMessage ??= usedRra.message;
    }
  } catch (e, s) {
    talker.error(
      'Production: $productName stocked, components not used up',
      e,
      s,
    );
    rraMessage = componentsNotDeductedMessage(productName, e);
  }

  // What this batch cost to make, averaged into the product's supply price
  // so its sales book the right COGS. A product without a recipe, or with a
  // component whose cost is unknown, keeps the cost its owner set.
  final unitCost = components.isEmpty
      ? null
      : comboUnitCost(components, componentVariants);
  final costs = deps.comboCosts;
  if (unitCost != null && costs != null) {
    final oldCost = (variant.supplyPrice ?? 0).toDouble();
    final newCost = movingAverageCost(
      onHandBefore: added.onHand - qty,
      oldCost: oldCost,
      qty: qty,
      unitCost: unitCost,
    );
    if ((newCost - oldCost).abs() > comboCostTolerance) {
      try {
        await costs.variantSupplyPrice(variant.id, newCost);
      } catch (e) {
        // The product keeps its old cost; the next batch averages again.
        talker.warning('Production: $productName cost not updated: $e');
      }
    }
  }

  final ownCost = (variant.supplyPrice ?? 0).toDouble();
  return ProductionStockResult(
    stocked: true,
    rraMessage: rraMessage,
    absorbUnitCost: components.isEmpty && ownCost > 0 ? ownCost : null,
  );
}

/// What the user is told when the product was stocked but its components
/// could not be used up.
String componentsNotDeductedMessage(String productName, Object error) =>
    '$productName is in stock, but its components were not deducted '
    '($error). Adjust the components\' stock by hand; do not record this '
    'output again.';

/// Takes [qty] units' worth of each component out of stock in one counter
/// decrement per stock (concurrent sales on other tills merge), and returns
/// what was used with each component's on-hand afterwards, for RRA.
/// Services and components with no stock record are skipped.
Future<List<PurchaseStockInLine>> _useUpComponents(
  List<Composite> components,
  Map<String, Variant> variants, {
  required double qty,
  required DatabaseSyncInterface capella,
}) async {
  if (components.isEmpty || variants.isEmpty) return const [];

  final usedByStock = <String, double>{};
  final variantByStock = <String, Variant>{};
  for (final component in components) {
    final v = variants[component.variantId];
    final stockId = v?.stockId;
    if (v == null || v.itemTyCd == '3' || stockId == null || stockId.isEmpty) {
      continue;
    }
    final perUnit = (component.qty ?? 0) > 0 ? component.qty! : 1.0;
    usedByStock[stockId] = (usedByStock[stockId] ?? 0) + perUnit * qty;
    variantByStock[stockId] = v;
  }
  if (usedByStock.isEmpty) return const [];

  await capella.batchDeductStocks(usedByStock);
  final after = await capella.batchGetStocksByIds(usedByStock.keys.toList());
  return [
    for (final entry in usedByStock.entries)
      PurchaseStockInLine(
        variant: variantByStock[entry.key]!,
        qty: entry.value,
        onHandAfter: math.max(0, after[entry.key]?.currentStock ?? 0),
        stockId: entry.key,
      ),
  ];
}

/// Whether [workOrder] may move to `in_progress`. Only a planned order
/// starts, so a second tap or a second till is a no-op.
bool canStartWorkOrder(WorkOrder workOrder) => workOrder.status == 'planned';
