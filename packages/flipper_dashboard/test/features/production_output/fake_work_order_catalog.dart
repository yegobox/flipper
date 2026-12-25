import 'dart:async';

import 'package:flipper_dashboard/features/production_output/services/work_order_catalog.dart';
import 'package:flipper_models/db_model_export.dart';

Variant catalogItem(String id, {String type = '1', String? unit = 'kg'}) =>
    Variant(
      id: id,
      name: id,
      branchId: 'b1',
      productId: '$id-p',
      stockId: '$id-s',
      itemTyCd: type,
      unit: unit,
    );

/// Answers the work order form from memory.
class FakeWorkOrderCatalog implements WorkOrderCatalog {
  final List<String> productSearches = [];
  final List<String> materialSearches = [];
  final Map<String, FutureOr<List<RecipeLine>>> recipes = {};
  Map<String, double> stock = {};
  bool failReads = false;
  Variant? details;

  /// Reads that answer only when the test says so.
  Future<Variant?>? pendingDetails;
  Future<Map<String, double>>? pendingStock;

  @override
  Future<List<Variant>> searchProducts(String search) async {
    if (search.isEmpty) return [];
    productSearches.add(search);
    return [catalogItem('Bread', type: '2'), catalogItem('Cake', type: '2')];
  }

  @override
  Future<List<Variant>> searchMaterials(String search) async {
    if (search.isEmpty) return [];
    materialSearches.add(search);
    return [catalogItem('Flour'), catalogItem('Sugar')];
  }

  @override
  Future<Variant?> variant(String id) async {
    if (failReads) throw StateError('offline');
    return pendingDetails ?? details;
  }

  @override
  Future<List<RecipeLine>> recipe(Variant product) async {
    if (failReads) throw StateError('offline');
    return await recipes[product.id] ?? [];
  }

  @override
  Future<Map<String, double>> onHand(Iterable<Variant> variants) async {
    if (failReads) throw StateError('offline');
    return pendingStock ?? stock;
  }
}
