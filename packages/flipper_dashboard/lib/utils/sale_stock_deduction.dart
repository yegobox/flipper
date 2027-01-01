import 'package:flipper_models/helpers/sale_completion_trace.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flipper_dashboard/utils/bounded_concurrency.dart';
import 'package:flipper_dashboard/utils/ebm_receipt_gate.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/rra_stock_reporting.dart';
import 'package:flipper_models/sync/utils/combo_cost.dart';
import 'package:flipper_models/sync/utils/combo_stock_lines.dart';
import 'package:flipper_models/sync/utils/pos_catalog_stock_filter.dart';
import 'package:flipper_services/proxy.dart';

/// Sale lines as stock sees them: a combo line becomes its components
/// ([expandComboLinesForStock]).
Future<List<TransactionItem>> saleLinesForStock(
  List<TransactionItem> transactionItems,
  DatabaseSyncInterface capella,
) {
  final box = ProxyService.box;
  return expandComboLinesForStock(
    transactionItems,
    capella: capella,
    businessId: box.getBusinessId(),
    branchId: box.getBranchId(),
  );
}

/// Reads on-hand qty per [Stock] id for non-service sale lines (before RRA sign).
///
/// With [variantsOut], the variants read on the way are added to it, so Pay
/// can check them without reading again. Services and combo parents are not
/// stock lines: only when the cart has some are they read, in one batch.
Future<Map<String, double>> loadPreSaleStockLevelsForLines(
  List<TransactionItem> transactionItems, {
  Map<String, Variant>? variantsOut,
}) async {
  final capella = ProxyService.getStrategy(Strategy.capella);
  final stockLines = await saleLinesForStock(transactionItems, capella);
  final candidates = stockLines.where((item) {
    if (isServiceItemType(item.itemTyCd)) return false;
    final vid = item.variantId;
    return vid != null && vid.isNotEmpty;
  }).toList();
  final variantIds = candidates.map((e) => e.variantId!).toSet().toList();
  if (variantsOut != null) {
    final stockVariantIds = variantIds.toSet();
    final extra = transactionItems
        .map((line) => line.variantId)
        .whereType<String>()
        .where((id) => id.isNotEmpty && !stockVariantIds.contains(id))
        .toSet()
        .toList();
    if (extra.isNotEmpty) {
      variantsOut.addAll(await capella.batchGetVariantsByIds(extra));
    }
  }
  if (candidates.isEmpty) return {};

  final variantsMap = await capella.batchGetVariantsByIds(variantIds);
  variantsOut?.addAll(variantsMap);

  final stockIds = <String>{};
  for (final item in candidates) {
    final sid = variantsMap[item.variantId!]?.stockId;
    if (sid != null && sid.isNotEmpty) stockIds.add(sid);
  }
  if (stockIds.isEmpty) return {};

  final stocksMap = await capella.batchGetStocksByIds(stockIds.toList());
  // Batch misses were re-read one await at a time; on a large cart that is a
  // second sequential pass over the whole line set.
  await forEachBounded(stockIds.where((sid) => !stocksMap.containsKey(sid)), (
    sid,
  ) async {
    final loaded = await capella.getStockById(id: sid);
    if (loaded != null && loaded.branchId.isNotEmpty) {
      stocksMap[sid] = loaded;
    }
  });

  final out = <String, double>{};
  for (final sid in stockIds) {
    final stock = stocksMap[sid];
    if (stock == null || stock.branchId.isEmpty) continue;
    final current = stock.currentStock;
    if (current != null) out[sid] = current;
  }
  return out;
}

/// Persists pre-sale on-hand levels before `saveSales` so deferred deduction and
/// RRA oversell capping use qty at Pay time (not after sign).
///
/// Returns the levels and, with [collectVariants], the cart's variants
/// ([loadPreSaleStockLevelsForLines]).
Future<({Map<String, double> levels, Map<String, Variant> variants})>
persistPreSaleStockSnapshot({
  required List<TransactionItem> transactionItems,
  required String transactionId,
  bool collectVariants = false,
}) async {
  final variants = <String, Variant>{};
  final levels = await loadPreSaleStockLevelsForLines(
    transactionItems,
    variantsOut: collectVariants ? variants : null,
  );
  final key = rraSaleStockSnapshotBoxKey(transactionId);
  if (levels.isEmpty) {
    ProxyService.box.remove(key: key);
  } else {
    await ProxyService.box.writeString(key: key, value: jsonEncode(levels));
  }
  return (levels: levels, variants: variants);
}

/// Applies Ditto stock decrements after RRA sign / sale success (not on Pay hot path).
///
/// [comboCosts] is where combo lines' costs are written (default: the app's
/// Ditto store, [ComboCostWriter.live]).
Future<Map<String, double>> applyDeferredSaleStockDeduction({
  required List<TransactionItem> transactionItems,
  required bool allowSellingBelowStock,
  required bool isProformaOrTraining,
  required String transactionId,
  ComboCostWriter? Function() comboCosts = ComboCostWriter.live,
}) async {
  final sw = Stopwatch()..start();
  final originalStockQuantities = <String, double>{};
  final capella = ProxyService.getStrategy(Strategy.capella);
  final rraSaleSnapshotKey = rraSaleStockSnapshotBoxKey(transactionId);
  final preSaleSnapshot = decodeRraSaleStockSnapshot(
    ProxyService.box.readString(key: rraSaleSnapshotKey),
  );

  final stockLines = await saleLinesForStock(transactionItems, capella);
  if (!isProformaOrTraining) {
    await _recordComboCosts(transactionItems, stockLines, comboCosts);
  }
  final candidateItems = stockLines.where((item) {
    if (isServiceItemType(item.itemTyCd)) return false;
    final vid = item.variantId;
    return vid != null && vid.isNotEmpty;
  }).toList();

  if (isProformaOrTraining || candidateItems.isEmpty) {
    logSaleCompletionStage(
      'deferred_stock_deduction',
      sw.elapsedMilliseconds,
      extra:
          'skipped=${isProformaOrTraining ? "proforma_training" : "no_stock_lines"}',
    );
    return originalStockQuantities;
  }

  final variantIds = candidateItems.map((e) => e.variantId!).toSet().toList();
  final variantsMap = await capella.batchGetVariantsByIds(variantIds);

  final stockIds = <String>{};
  for (final item in candidateItems) {
    final v = variantsMap[item.variantId!];
    final sid = v?.stockId;
    if (sid != null && sid.isNotEmpty) stockIds.add(sid);
  }

  final stocksMap = await capella.batchGetStocksByIds(stockIds.toList());
  // Batch misses were re-read one await at a time; on a large cart that is a
  // second sequential pass over the whole line set.
  await forEachBounded(stockIds.where((sid) => !stocksMap.containsKey(sid)), (
    sid,
  ) async {
    final loaded = await capella.getStockById(id: sid);
    if (loaded != null && loaded.branchId.isNotEmpty) {
      stocksMap[sid] = loaded;
    }
  });

  final unshippedItems = candidateItems.where((item) {
    return !saleLineAlreadyStockDeducted(
      item: item,
      variantsByVariantId: variantsMap,
      stocksByStockId: stocksMap,
      preSaleStockByStockId: preSaleSnapshot,
    );
  }).toList();

  // `quantityShipped` is written after the deduct, so a retry, an Orders
  // re-sync or a bar-tab handover landing in that gap used to take the stock
  // out a second time. Claim each stored line first (a combo's components
  // share their combo line); only lines this attempt claimed are deducted.
  final saleLinesById = {for (final line in transactionItems) line.id: line};
  String ownerOf(TransactionItem item) {
    final comboId = comboLineIdOf(item.id);
    return comboId != null && saleLinesById.containsKey(comboId)
        ? comboId
        : item.id;
  }

  // Only lines whose stock row is here are worth a claim: a line skipped
  // below (stock not synced yet) must stay unclaimed so a later retry can
  // still deduct it.
  bool stockReady(TransactionItem item) {
    final stock = stocksMap[variantsMap[item.variantId!]?.stockId];
    return stock != null &&
        stock.branchId.isNotEmpty &&
        stock.currentStock != null;
  }

  final readyItems = unshippedItems.where(stockReady).toList();
  final claimed = readyItems.isEmpty
      ? <String>{}
      : await capella.claimSaleLineStockDeduction(
          readyItems.map(ownerOf).toSet().toList(),
        );
  final itemsNeedingDeduction = readyItems
      .where((item) => claimed.contains(ownerOf(item)))
      .toList();

  if (itemsNeedingDeduction.isEmpty) {
    logSaleCompletionStage(
      'deferred_stock_deduction',
      sw.elapsedMilliseconds,
      extra: 'skipped=already_deducted',
    );
    return originalStockQuantities;
  }

  final qtyDeltaPerStock = <String, double>{};
  for (final item in itemsNeedingDeduction) {
    final v = variantsMap[item.variantId!];
    final sid = v?.stockId;
    if (sid == null || sid.isEmpty) continue;
    qtyDeltaPerStock[sid] = (qtyDeltaPerStock[sid] ?? 0) + item.qty.toDouble();
  }

  final deductByStockId = <String, double>{};
  final deductedStockIds = <String>{};
  for (final e in qtyDeltaPerStock.entries) {
    final sid = e.key;
    final delta = e.value;
    final stock = stocksMap[sid];
    if (stock == null || stock.branchId.isEmpty) continue;
    final current = stock.currentStock;
    if (current == null) continue;

    originalStockQuantities[sid] = current;
    deductedStockIds.add(sid);

    // Deduct the whole line. `batchDeductStocks` stops at what is on hand on a
    // fresh read of the COUNTER inside the write, so selling below stock never
    // goes negative. The absolute `0` this used to set from the earlier read
    // restarted the counter, which discarded any sale another till made in
    // between (and, at zero stock, is exactly when several tills race).
    if (delta > 0) {
      deductByStockId[sid] = delta;
    }
  }

  if (deductByStockId.isEmpty) {
    await capella.releaseSaleLineStockDeduction(claimed);
    talker.warning(
      'Deferred stock deduction: no stock rows updated for $transactionId '
      '(lines=${itemsNeedingDeduction.length})',
    );
  } else {
    try {
      await capella.batchDeductStocks(deductByStockId);
    } catch (_) {
      // Nothing was taken out: let the retry have the lines back.
      await capella.releaseSaleLineStockDeduction(claimed);
      rethrow;
    }
    await _deferMarkItemsQuantityShipped(
      capella: capella,
      items: itemsNeedingDeduction,
      deductedStockIds: deductedStockIds,
      variantsMap: variantsMap,
      saleLinesById: saleLinesById,
    );
  }

  // Keep pre-sale snapshot for RRA oversell cap until sync finishes (rw_tax finally).
  if (!allowSellingBelowStock || originalStockQuantities.isEmpty) {
    if (preSaleSnapshot == null || preSaleSnapshot.isEmpty) {
      ProxyService.box.remove(key: rraSaleSnapshotKey);
    }
  } else if (preSaleSnapshot == null || preSaleSnapshot.isEmpty) {
    await ProxyService.box.writeString(
      key: rraSaleSnapshotKey,
      value: jsonEncode(originalStockQuantities),
    );
  }

  logSaleCompletionStage(
    'deferred_stock_deduction',
    sw.elapsedMilliseconds,
    extra:
        'lines=${itemsNeedingDeduction.length} stocks=${deductByStockId.length}',
  );
  return originalStockQuantities;
}

/// A combo line costs what its components cost now ([comboLineCosts]): its
/// `splyAmt`, which the data-connector books as COGS, and, when it has
/// drifted, the combo's own supply price. Older combos were saved with their
/// components' selling prices as cost; this corrects them on their next sale.
Future<void> _recordComboCosts(
  List<TransactionItem> saleLines,
  List<TransactionItem> stockLines,
  ComboCostWriter? Function() resolveWriter,
) async {
  final costs = comboLineCosts(stockLines);
  if (costs.isEmpty) return;
  final writer = resolveWriter();
  if (writer == null) return;
  final linesById = {for (final line in saleLines) line.id: line};
  final variantCosts = <String, double>{};
  for (final entry in costs.entries) {
    final line = linesById[entry.key];
    final qty = line?.qty.toDouble() ?? 0;
    if (line == null || qty <= 0) continue;
    final unit = entry.value / qty;
    try {
      if (((line.splyAmt ?? 0) - entry.value).abs() > comboCostTolerance) {
        await writer.lineSupplyCost(line.id, unit, qty);
      }
    } catch (e) {
      talker.warning('Combo line cost not recorded for ${line.id}: $e');
    }
    final variantId = line.variantId;
    if (variantId != null &&
        ((line.supplyPrice ?? 0) - unit).abs() > comboCostTolerance) {
      variantCosts[variantId] = unit;
    }
  }
  for (final entry in variantCosts.entries) {
    try {
      await writer.variantSupplyPrice(entry.key, entry.value);
    } catch (e) {
      talker.warning('Combo cost not updated for ${entry.key}: $e');
    }
  }
}

Future<void> _deferMarkItemsQuantityShipped({
  required dynamic capella,
  required List<TransactionItem> items,
  required Set<String> deductedStockIds,
  required Map<String, Variant> variantsMap,
  required Map<String, TransactionItem> saleLinesById,
}) async {
  try {
    // One Ditto round trip per line, awaited before the till says "Payment
    // Successful" — the single biggest per-item cost on the Pay path. The work
    // is independent and idempotent per line, so a bounded window is safe and
    // turns 100 sequential trips into ~13.
    final deducted = items.where((item) {
      final sid = variantsMap[item.variantId!]?.stockId;
      return sid != null && deductedStockIds.contains(sid);
    });
    // A combo's component lines are not stored: the combo line takes the mark.
    final shippable = saleLinesToMarkShipped(deducted, saleLinesById);

    await forEachBounded(shippable, (item) async {
      item.quantityShipped = item.qty.toInt();
      await capella.updateTransactionItem(
        transactionItemId: item.id,
        quantityShipped: item.quantityShipped,
        ignoreForReport: false,
        skipParentSaleSubtotalRecalc: true,
      );
    });
  } catch (e, s) {
    talker.warning('Deferred quantityShipped update failed: $e\n$s');
  }
}

void scheduleDeferredSaleStockDeduction({
  required List<TransactionItem> transactionItems,
  required bool allowSellingBelowStock,
  required bool isProformaOrTraining,
  required String transactionId,
}) {
  unawaited(
    applyDeferredSaleStockDeduction(
      transactionItems: transactionItems,
      allowSellingBelowStock: allowSellingBelowStock,
      isProformaOrTraining: isProformaOrTraining,
      transactionId: transactionId,
    ).catchError((e, s) {
      talker.error('Deferred stock deduction failed: $e', s);
      return <String, double>{};
    }),
  );
}

/// Local stock decrement, then RRA `saveStockItems` → `saveStockMaster` (after saveSales).
Future<void> runPostSaleStockDeductionAndRraSync({
  required List<TransactionItem> transactionItems,
  required bool allowSellingBelowStock,
  required bool isProformaOrTraining,
  required String transactionId,
  required ITransaction transaction,
  required String receiptType,
  String? sarTyCd,
}) async {
  await applyDeferredSaleStockDeduction(
    transactionItems: transactionItems,
    allowSellingBelowStock: allowSellingBelowStock,
    isProformaOrTraining: isProformaOrTraining,
    transactionId: transactionId,
  );

  if (isProformaOrTraining) return;

  final highestInvcNo = resolvePostSaleInvoiceNo(
    invoiceNumber: transaction.invoiceNumber,
    receiptNumber: transaction.receiptNumber,
    totalReceiptNumber: transaction.totalReceiptNumber,
  );
  if (highestInvcNo == null) {
    talker.warning(
      'Skipping post-sale RRA stock sync: missing invoice/receipt number on ${transaction.id}',
    );
    return;
  }

  final stockIoSarTyCd = resolveRraStockIoSarTyCd(
    sarTyCd: sarTyCd,
    receiptType: receiptType,
    transactionSarTyCd: transaction.sarTyCd,
  );

  talker.info(
    'Post-sale RRA stock sync: txn=${transaction.id} invc=$highestInvcNo '
    'sarTyCd=$stockIoSarTyCd lines=${transactionItems.length}',
  );

  await ProxyService.tax.syncStockAfterSuccessfulSaveSales(
    receiptType: receiptType,
    items: transactionItems,
    transaction: transaction,
    highestInvcNo: highestInvcNo,
    sarTyCd: stockIoSarTyCd,
  );
}

/// Awaits local stock deduction, then schedules RRA I/O without blocking the till.
Future<void> runLocalStockDeductionThenScheduleRra({
  required List<TransactionItem> transactionItems,
  required bool allowSellingBelowStock,
  required bool isProformaOrTraining,
  required String transactionId,
  required ITransaction transaction,
  required String receiptType,
  String? sarTyCd,
}) async {
  await applyDeferredSaleStockDeduction(
    transactionItems: transactionItems,
    allowSellingBelowStock: allowSellingBelowStock,
    isProformaOrTraining: isProformaOrTraining,
    transactionId: transactionId,
  );

  if (isProformaOrTraining) return;

  // A branch with no EBM registration has no RRA to report stock to. Without
  // this the till spent the wait on a call that could only fail, on a sale
  // that was never going to be signed (`branch=no_tax_receipt`).
  if (!await ebmWillSignReceipt()) {
    talker.debug(
      'Skipping post-sale RRA stock sync: branch is not EBM-registered '
      '(txn=$transactionId)',
    );
    return;
  }

  final highestInvcNo = resolvePostSaleInvoiceNo(
    invoiceNumber: transaction.invoiceNumber,
    receiptNumber: transaction.receiptNumber,
    totalReceiptNumber: transaction.totalReceiptNumber,
  );
  if (highestInvcNo == null) {
    talker.warning(
      'Skipping post-sale RRA stock sync: missing invoice/receipt number on ${transaction.id}',
    );
    return;
  }

  final stockIoSarTyCd = resolveRraStockIoSarTyCd(
    sarTyCd: sarTyCd,
    receiptType: receiptType,
    transactionSarTyCd: transaction.sarTyCd,
  );

  talker.info(
    'Post-sale RRA stock sync: txn=${transaction.id} invc=$highestInvcNo '
    'sarTyCd=$stockIoSarTyCd lines=${transactionItems.length}',
  );

  unawaited(
    ProxyService.tax
        .syncStockAfterSuccessfulSaveSales(
          receiptType: receiptType,
          items: transactionItems,
          transaction: transaction,
          highestInvcNo: highestInvcNo,
          sarTyCd: stockIoSarTyCd,
        )
        .catchError((Object e, StackTrace s) {
          talker.error('Post-sale RRA stock sync failed: $e', s);
        }),
  );
}

void schedulePostSaleStockDeductionAndRraSync({
  required List<TransactionItem> transactionItems,
  required bool allowSellingBelowStock,
  required bool isProformaOrTraining,
  required String transactionId,
  required ITransaction transaction,
  required String receiptType,
  String? sarTyCd,
}) {
  unawaited(
    runLocalStockDeductionThenScheduleRra(
      transactionItems: transactionItems,
      allowSellingBelowStock: allowSellingBelowStock,
      isProformaOrTraining: isProformaOrTraining,
      transactionId: transactionId,
      transaction: transaction,
      receiptType: receiptType,
      sarTyCd: sarTyCd,
    ).catchError((e, s) {
      talker.error('Post-sale stock deduction / RRA sync failed: $e', s);
    }),
  );
}
