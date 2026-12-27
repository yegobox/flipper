import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_dashboard/utils/branch_transfer_stock.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:flutter/material.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';

/// Creates an outgoing branch transfer from the POS sale cart and dispatches it
/// at once: source stock decrements now, and the destination's stock goes up
/// when that branch confirms receipt ([StockTransferReceiveLogic]).
///
/// Missing destination variants are prepared at dispatch via
/// [StockRequestApprovalLogic] (`VariantBranch` + new [Variant]).
class BranchTransferService with StockRequestApprovalLogic {
  BranchTransferService({
    this.sendSms = SmsNotificationService.sendOrderRequestNotification,
  });

  /// Texts the destination branch. Tests replace it to read the message.
  final Future<void> Function({
    required String receiverBranchId,
    required String orderDetails,
    required String requesterPhone,
  })
  sendSms;

  /// Clamps each line to `1…on-hand`, creates [InventoryRequest]
  /// (`main` = source, `sub` = destination), then auto-approves.
  ///
  /// Returns the request id. Throws [StateError] / [Exception] on validation
  /// or stock failures.
  Future<String> confirmBranchTransfer({
    required BuildContext context,
    required List<TransactionItem> items,
    required String sourceBranchId,
    required String destinationBranchId,
    String? destinationBranchName,

    /// Who carries it; the destination then confirms the handover.
    TransferDriver? driver,
  }) async {
    final l10n = FlipperL10n.current;
    if (items.isEmpty) {
      throw StateError(l10n.addItemsBeforeTransferring);
    }
    if (destinationBranchId.isEmpty || destinationBranchId == sourceBranchId) {
      throw StateError(l10n.branchTransferSelectDifferentBranch);
    }
    // A line tapped moments ago may exist only on screen; finalizing the cart
    // would then write to an item id the store has never seen.
    if (items.any((i) => OptimisticCartIds.isOptimistic(i.id))) {
      throw StateError(l10n.branchTransferCartStillSaving);
    }

    final variantIds = items
        .map((i) => i.variantId)
        .whereType<String>()
        .where((id) => id.trim().isNotEmpty)
        .toList();
    final onHandByVariant = await resolveCapellaOnHandByVariantIds(variantIds);

    final clamped = <TransactionItem>[];
    for (final item in items) {
      if (item.variantId == null || item.variantId!.isEmpty) {
        throw Exception(l10n.branchTransferItemMissingVariant(item.name));
      }
      final resolved = onHandByVariant[item.variantId!];
      final onHand = resolved?.onHand ?? 0;
      final requested = item.qty.round();
      if (requested < 1) {
        throw Exception('${item.name}: quantity must be at least 1');
      }
      if (resolved?.variant == null) {
        talker.error(
          'Branch transfer: variant ${item.variantId} not found in Capella '
          'for ${item.name}',
        );
        throw Exception(
          '${item.name}: product record not found; refresh catalog and retry',
        );
      }
      if (resolved?.stock == null || onHand < 1) {
        talker.error(
          'Branch transfer: no Capella stock for ${item.name} '
          '(variant=${item.variantId}, stockId=${resolved?.variant?.stockId}, '
          'onHand=$onHand)',
        );
        throw Exception(
          '${item.name}: no stock available to transfer '
          '(on hand: ${onHand.toInt()})',
        );
      }
      final qty = requested > onHand.toInt() ? onHand.toInt() : requested;
      if (qty < 1) {
        throw Exception(
          '${item.name}: no stock available to transfer (on hand: ${onHand.toInt()})',
        );
      }
      if (qty < requested) {
        talker.info(
          'Branch transfer: clamped ${item.name} from $requested to $qty '
          '(on hand: ${onHand.toInt()})',
        );
      }
      clamped.add(
        item.copyWith(
          qty: qty.toDouble(),
          quantityRequested: qty,
          quantityApproved: 0,
        ),
      );
    }

    final requestId = await ProxyService.getStrategy(Strategy.capella)
        .createStockRequest(
          clamped,
          mainBranchId: sourceBranchId,
          subBranchId: destinationBranchId,
        );

    final requests = await ProxyService.getStrategy(
      Strategy.capella,
    ).requests(requestId: requestId);
    if (requests.isEmpty) {
      throw Exception(l10n.branchTransferCreatedNotLoaded);
    }

    final request = requests.first;
    // Prefer embedded items from create; otherwise load by request id.
    var requestItems = request.transactionItems;
    if (requestItems == null || requestItems.isEmpty) {
      requestItems = await ProxyService.getStrategy(
        Strategy.capella,
      ).transactionItems(requestId: requestId);
    }

    // Ensure quantityRequested is set for approval checks.
    request.transactionItems = requestItems
        .map(
          (i) => i.copyWith(
            quantityRequested:
                i.quantityRequested ?? i.qty.round().clamp(1, 1 << 30),
          ),
        )
        .toList();

    // Approval path expects [request.branch] (= destination / requester).
    if (request.branch == null && request.subBranchId != null) {
      request.branch = await ProxyService.getStrategy(
        Strategy.capella,
      ).branch(serverId: request.subBranchId);
    }

    final approved = await approveRequest(
      request: request,
      context: context,
      driver: driver,
      // Caller (POS) shows a single bottom success toast.
      suppressCompletionSnackbars: true,
    );
    if (!approved) {
      // Request stays pending; do not notify or signal cart finalization.
      throw Exception(l10n.branchTransferApprovalIncomplete);
    }

    await _notifyTransferCompleted(
      requestId: requestId,
      itemCount: clamped.length,
      sourceBranchId: sourceBranchId,
      destinationBranchId: destinationBranchId,
    );

    talker.info(
      'Branch transfer $requestId: ${clamped.length} item(s) '
      '$sourceBranchId → $destinationBranchId',
    );
    return requestId;
  }

  /// Destination SMS (stock on the way). Source UI uses the POS bottom snackbar — do not fire
  /// an in-app stock-transfer banner here (that was stacking on the snackbar).
  Future<void> _notifyTransferCompleted({
    required String requestId,
    required int itemCount,
    required String sourceBranchId,
    required String destinationBranchId,
  }) async {
    final l10n = FlipperL10n.current;

    try {
      final sourceConfig = await SmsNotificationService.getBranchSmsConfig(
        sourceBranchId,
      );
      final sourcePhone = sourceConfig?.smsPhoneNumber ?? '';
      await sendSms(
        receiverBranchId: destinationBranchId,
        orderDetails: l10n.branchTransferSmsOnTheWay(
          itemCount,
          shortRequestReference(requestId),
        ),
        requesterPhone: sourcePhone,
      );
    } catch (e, s) {
      talker.error('Destination transfer SMS failed', e, s);
    }
  }

  /// Drops every line from the transfer cart (Clear in transfer mode).
  Future<void> clearCart({required String transactionId}) {
    return ProxyService.getStrategy(
      Strategy.capella,
    ).deleteAllTransactionItems(transactionId: transactionId);
  }

  /// Marks the sale cart transaction as ordering/completed so a fresh pending
  /// sale cart is created (mirrors warehouse [placeFinalOrder] cleanup).
  Future<void> finalizeCartAfterTransfer({
    required ITransaction transaction,
    required List<TransactionItem> items,
  }) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).markItemAsDoneWithTransaction(
      isDoneWithTransaction: true,
      inactiveItems: items,
      ignoreForReport: false,
      pendingTransaction: transaction,
    );
    await ProxyService.getStrategy(
      Strategy.capella,
    ).updateTransaction(transaction: transaction, status: ORDERING);
  }
}
