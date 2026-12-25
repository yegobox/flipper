import 'dart:async';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';

/// Taking stock failed for at least one item. [taken] already left stock.
class StockDeductionException implements Exception {
  const StockDeductionException({required this.taken, required this.cause});

  final Map<String, double> taken;
  final Object cause;

  @override
  String toString() => 'Stock was not fully deducted: $cause';
}

abstract class StockInterface {
  Future<Stock?> getStockById({required String id});

  // [updateStock]'s [observedQty]: the quantity the operator saw when they chose
  // an absolute [currentStock] (product editor, recount). When set, the write
  // is applied as the movement `currentStock - observedQty` instead of
  // overwriting, so sales and receipts made since are kept. Leave it null only
  // for a genuine "the stock is exactly N" (a brand-new item).

  /// Loads many stocks in as few round-trips as possible (Capella: single Ditto query).
  Future<Map<String, Stock>> batchGetStocksByIds(List<String> ids);

  Future<void> updateStock({
    required String stockId,
    double? qty,
    double? rsdQty,
    double? initialStock,
    bool? ebmSynced,
    double? currentStock,
    double? value,
    bool appending = false,
    DateTime? lastTouched,
    double? observedQty,
  });

  /// Replaces [currentStock] and [rsdQty] for many stocks (non-appending), in fewer
  /// round-trips than repeated [updateStock] (Capella: parallel Ditto UPDATEs).
  Future<void> batchUpdateStocks(
    Map<String, ({double currentStock, double rsdQty})> byStockId,
  );

  /// Subtract quantities via Capella [currentStockMilli] COUNTER (+ register dual-write).
  ///
  /// Prefer this for sale deducts so concurrent tills merge increments. Falls back
  /// to absolute updates on non-Capella strategies.
  ///
  /// Stops at zero as this device sees the stock, so it returns what was
  /// really taken: less than asked when too little was held, 0 with no stock
  /// record. Every stock is tried even if one fails; then it throws
  /// [StockDeductionException], which says what was taken.
  Future<Map<String, double>> batchDeductStocks(
    Map<String, double> deltaByStockId,
  );

  /// Claims the stock deduction of stored sale lines, atomically on this
  /// device: returns the ids that were NOT claimed before. A line that comes
  /// back is the caller's to deduct; one that does not was already deducted
  /// (or is being deducted) by an earlier attempt, a retry or a handover.
  ///
  /// The claim is written *before* the deduct, unlike `quantityShipped`,
  /// which trails it and so let a retry in that gap deduct twice. Strategies
  /// without Ditto claim every id (the old marker stays the guard).
  Future<Set<String>> claimSaleLineStockDeduction(List<String> lineIds);

  /// Gives back claims taken by [claimSaleLineStockDeduction] when the deduct
  /// that followed them failed, so the retry can run.
  Future<void> releaseSaleLineStockDeduction(Iterable<String> lineIds);

  Future<List<InventoryRequest>> requests({required String requestId});
  Future<Stock> saveStock({
    Variant? variant,
    required double rsdQty,
    required String productId,
    required String variantId,
    required String branchId,
    String? id,
    required double currentStock,
    required double value,
  });
  Stream<List<InventoryRequest>> requestsStream({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  });
  Stream<List<InventoryRequest>> requestsStreamOutgoing({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  });

  /// One-shot fetch of stock requests / transfers **to** [destinationBranchId]
  /// (`subBranchId`). Status mirrors stream rules; date range is applied in-memory.
  Future<List<InventoryRequest>> stockRequestsToBranch({
    required String destinationBranchId,
    DateTime? start,
    DateTime? end,
    String status = 'all',
    int limit = 500,
  });

  Stream<Stock?> watchStockByVariantId({required String stockId});

  /// Live map of stock id → row for a bounded id set (single Ditto observer).
  Stream<Map<String, Stock?>> watchStocksByIds(List<String> stockIds);
  Future<String> createStockRequest(
    List<TransactionItem> items, {
    required String mainBranchId,
    required String subBranchId,
    String? deliveryNote,
    String? orderNote,
    String? financingId,
    String? requestId,
  });
  FutureOr<void> updateStockRequest({
    required String stockRequestId,
    DateTime? updatedAt,
    String? status,
    String? approvedBy,
    DateTime? approvedAt,
    String? deliveryNote,
    String? orderNote,
  });

  /// Transfers assigned to [driverUserId] as driver, from any branch.
  Stream<List<InventoryRequest>> requestsStreamForDriver({
    required String driverUserId,
    int limit = 50,
  });

  /// One request, live (null while it is not on this device).
  Stream<InventoryRequest?> requestStream({required String requestId});

  /// Writes [fields] onto the `stock_requests` document [requestId] as-is
  /// (top-level fields only). Each branch writes only its own transfer fields.
  Future<void> updateStockRequestFields({
    required String requestId,
    required Map<String, dynamic> fields,
  });

  /// Recent requests where [branchId] is the sender or the requester.
  Future<List<InventoryRequest>> stockRequestsForBranch({
    required String branchId,
    int limit = 200,
  });

  Future<void> updateStockRequestItem({
    required String requestId,
    required String transactionItemId,
    int? quantityApproved,

    /// Added to the stored quantityApproved, read inside the same
    /// read-modify-write, so a second approval never overwrites the first.
    int? addQuantityApproved,
    int? quantityRequested,
    bool? ignoreForReport,
  });
}
