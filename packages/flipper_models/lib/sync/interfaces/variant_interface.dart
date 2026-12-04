import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';

/// Interface for variant operations
abstract class VariantInterface {
  Future<PagedVariants> variants({
    required String branchId,
    String? productId,
    int? page,
    String? variantId,
    String? name,
    String? bcd,
    String? pchsSttsCd,
    String? purchaseId,
    int? itemsPerPage,
    String? imptItemSttsCd,
    bool forPurchaseScreen = false,
    bool excludeApprovedInWaitingOrCanceledItems = false,
    bool fetchRemote = false,
    bool forImportScreen = false,
    bool? stockSynchronized,
    List<String>? taxTyCds,
    bool scanMode = false,
    String? itemTyCd,

    /// Skips the COUNT(*) pass when the caller already knows the total for this
    /// filter (page switching re-uses the count taken on the first page).
    bool countTotal = true,

    /// POS grid stock filter: true lists only sellable items, false only
    /// sold-out ones, null everything. Ignored while searching by name or
    /// barcode, so a search still finds a sold-out product.
    bool? inStock,

    /// Variant ids never to list — the POS catalog passes the branch's hotel
    /// room items, which are sold at the front desk, not rung up at the till.
    List<String>? excludeVariantIds,
  });
  Future<Variant?> getVariant({required String id});

  /// Loads many variants in as few round-trips as possible (Capella: single Ditto query).
  /// Map keys include variant [Variant.id] and Ditto `_id` when they differ.
  Future<Map<String, Variant>> batchGetVariantsByIds(List<String> ids);

  Future<int> addVariant({
    required List<Variant> variations,
    required String branchId,
    required bool skipRRaCall,
    String operation = 'create',
  });

  Future<List<IUnit>> units({required String branchId});

  Future<int> addUnits<T>({required List<Map<String, dynamic>> units});
  // Future<void> updateIoFunc(
  //     {required Variant variant, Purchase? purchase, double? approvedQty});
  FutureOr<void> updateVariant({
    required List<Variant> updatables,
    String? color,
    String? taxTyCd,
    String? variantId,
    double? newRetailPrice,
    double? retailPrice,
    Map<String, String>? rates,
    double? supplyPrice,
    Map<String, String>? dates,
    String? selectedProductType,
    String? productId,
    String? productName,
    String? unit,
    String? pkgUnitCd,
    DateTime? expirationDate,
    bool? ebmSynced,
    String? categoryId,
    double? dcRt,
    Purchase? purchase,

    /// this is used when we need to update variant without updating IO
    /// case of Normal refund as this might have been updated before
    bool updateIo = true,
    double? prc,
    num? approvedQty,
    num? invoiceNumber,
    double? dftPrc,
    String? propertyTyCd,
    String? roomTypeCd,
    String? ttCatCd,
  });

  FutureOr<Variant> addStockToVariant({required Variant variant, Stock? stock});

  /// Gets a list of expired items for inventory dashboard
  ///
  /// [branchId] - The branch ID to filter items by
  /// [daysToExpiry] - Optional, include items expiring within this many days
  /// [limit] - Optional, limit the number of results returned
  Future<List<Variant>> getExpiredItems({
    required String branchId,
    int? daysToExpiry,
    int? limit,
  });
  Future<List<Variant>> variantsByStockId({required String stockId});
}
