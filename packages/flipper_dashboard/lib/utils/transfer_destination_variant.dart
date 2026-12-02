import 'package:flipper_dashboard/utils/branch_transfer_stock.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/proxy.dart';
import 'package:uuid/uuid.dart';

/// Finds or creates the receiving branch's own variant for [sourceVariant],
/// without moving any stock.
///
/// Runs on the sender's device at dispatch: the receiver's device may not have
/// the sender's variants synced, so the sender prepares the receiver's variant
/// and the request records its id ([InventoryRequest.destVariants]).
///
/// The destination POS catalog filters variants by a tax-code set derived from
/// ITS VAT setting, so the variant is (re-)coded for the destination regime.
Future<Variant> prepareTransferDestinationVariant({
  required Variant sourceVariant,
  required String sourceBranchId,
  required String destinationBranchId,
}) async {
  final capella = ProxyService.getStrategy(Strategy.capella);

  sourceVariant.isShared = true;
  await capella.updateVariant(updatables: [sourceVariant]);

  // Local-first to stay off the network for the operator's own branch.
  var destEbm = await ProxyService.strategy.ebm(
    branchId: destinationBranchId,
    fetchRemote: false,
  );
  destEbm ??= await ProxyService.strategy.ebm(
    branchId: destinationBranchId,
    fetchRemote: true,
  );
  final bool destVatEnabled = destEbm?.vatEnabled ?? false;

  final existingMapping = await capella.variantBranch(
    variantId: sourceVariant.id,
    destinationBranchId: destinationBranchId,
  );
  if (existingMapping != null) {
    final existing = await capella.getVariant(id: existingMapping.newVariantId);
    if (existing != null) {
      prepareDestinationVariantForPosCatalog(existing);
      // Heal tax coding for the destination VAT regime: variants created by an
      // earlier transfer may carry the source branch's code.
      final healCode = destinationTaxTyCd(
        sourceTaxTyCd: existing.taxTyCd,
        destVatEnabled: destVatEnabled,
      );
      if (existing.taxTyCd != healCode) {
        existing.taxTyCd = healCode;
        existing.taxName = healCode;
        existing.taxPercentage = destinationTaxPercentage(
          taxTyCd: healCode,
          fallback: existing.taxPercentage,
        );
      }
      await capella.updateVariant(updatables: [existing]);
      return existing;
    }
  }

  final String newVariantId = const Uuid().v4();
  final destTaxTyCd = destinationTaxTyCd(
    sourceTaxTyCd: sourceVariant.taxTyCd,
    destVatEnabled: destVatEnabled,
  );
  final newVariant = sourceVariant.copyWith(
    id: newVariantId,
    modrId: const Uuid().v4().substring(0, 5),
    isShared: true,
    branchId: destinationBranchId,
    taxTyCd: destTaxTyCd,
    taxName: destTaxTyCd,
    taxPercentage: destinationTaxPercentage(
      taxTyCd: destTaxTyCd,
      fallback: sourceVariant.taxPercentage,
    ),
    lastTouched: DateTime.now().toUtc(),
  );
  prepareDestinationVariantForPosCatalog(newVariant);
  // copyWith carried the SOURCE branch's stock/stockId over; without this the
  // destination variant shares the source's stock document (and its
  // currentStockMilli COUNTER), so the transfer adds to and deducts from the
  // same on-hand.
  detachInheritedStockLink(newVariant);

  final created = await capella.create<Variant>(data: newVariant);
  if (created == null) {
    throw Exception('Failed to create new variant');
  }

  final sourceBranch = await capella.branch(serverId: sourceBranchId);
  if (sourceBranch == null) {
    throw Exception('Source branch not found');
  }
  await capella.create<VariantBranch>(
    data: VariantBranch(
      variantId: sourceVariant.id,
      newVariantId: newVariantId,
      sourceBranchId: sourceBranch.id,
      destinationBranchId: destinationBranchId,
    ),
  );

  talker.info(
    'Branch transfer destination variant created: ${created.id} '
    '"${created.name}" branch=$destinationBranchId taxTyCd=${created.taxTyCd}',
  );
  return created;
}

/// Adds [qty] to [destVariant]'s stock at [destinationBranchId] and links the
/// stock document to the variant for the POS catalog.
Future<Variant> creditTransferDestination({
  required Variant destVariant,
  required String destinationBranchId,
  required int qty,
}) async {
  final stock = await applyDestinationStockDelta(
    destVariant: destVariant,
    destinationBranchId: destinationBranchId,
    approvedQuantity: qty,
  );
  destVariant
    ..stock = stock
    ..stockId = stock.id;
  await ProxyService.getStrategy(
    Strategy.capella,
  ).updateVariant(updatables: [destVariant]);
  talker.info(
    'Branch transfer credit: destVariant=${destVariant.id} '
    'branch=$destinationBranchId +$qty -> ${stock.currentStock}',
  );
  return destVariant;
}

/// Takes [qty] back out of [destVariant]'s stock (a duplicate receive another
/// device already credited). An atomic counter decrement, like the credit.
Future<void> debitTransferDestination({
  required Variant destVariant,
  required int qty,
}) async {
  if (qty < 1) return;
  final stockId = (destVariant.stockId?.trim().isNotEmpty ?? false)
      ? destVariant.stockId!
      : destinationTransferStockId(destVariant.id);
  await ProxyService.getStrategy(Strategy.capella).updateStock(
    stockId: stockId,
    currentStock: -qty.toDouble(),
    appending: true,
    lastTouched: DateTime.now().toUtc(),
    ebmSynced: false,
  );
  talker.info(
    'Branch transfer duplicate taken back: destVariant=${destVariant.id} '
    'stock=$stockId -$qty',
  );
}
