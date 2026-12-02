import 'package:flipper_dashboard/utils/transfer_destination_variant.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';

/// What one Receive did.
class TransferReceiveResult {
  const TransferReceiveResult({
    this.receivedUnits = 0,
    this.lostUnits = 0,
    this.failedLines = 0,
    this.fulfilled = false,
    this.rra = BranchTransferRraResult.skipped,
  });

  /// Nothing was outstanding (already received, maybe on another device).
  static const nothingToReceive = TransferReceiveResult();

  final int receivedUnits;
  final int lostUnits;

  /// Lines whose stock could not be added; their claim was undone so they
  /// stay outstanding for another try.
  final int failedLines;
  final bool fulfilled;
  final BranchTransferRraResult rra;

  bool get didAnything => receivedUnits > 0 || lostUnits > 0;
}

/// The receiving branch confirms what arrived from a transfer.
///
/// Only what arrived goes into this branch's stock and RRA (`04`). Units sent
/// but not received are recorded as lost in transit; the sender's stock is
/// not given back.
mixin StockTransferReceiveLogic {
  DatabaseSyncInterface get _store =>
      ProxyService.getStrategy(Strategy.capella);

  /// Receives [requestId]. [receivedByItemId] holds what arrived per line;
  /// a line left out counts as fully arrived. Each line is clamped to what is
  /// outstanding, so a repeated or concurrent Receive adds nothing.
  Future<TransferReceiveResult> receiveTransfer({
    required String requestId,
    Map<String, int> receivedByItemId = const {},
    String? userId,
    TransferHandoverProof? handover,
  }) async {
    final request = (await _store.requests(requestId: requestId)).firstOrNull;
    if (request == null) {
      throw StateError('Transfer $requestId not found');
    }
    // With a driver assigned, the goods are counted only after the driver's
    // phone confirmed the handover (or a manager recorded why it could not).
    if (transferNeedsHandover(request) && handover == null) {
      throw HandoverRequiredException(requestId);
    }
    final destinationBranchId = request.subBranchId;
    if (destinationBranchId == null || destinationBranchId.isEmpty) {
      throw StateError('Transfer $requestId has no receiving branch');
    }

    final items = request.transactionItems ?? const <TransactionItem>[];
    final receipts = Map<String, TransferLineReceipt>.of(request.receipts);
    final claims = <TransactionItem, ({int received, int lost})>{};
    for (final item in items) {
      final outstanding = transferOutstanding(request, item);
      if (outstanding <= 0) continue;
      final asked = receivedByItemId[item.id] ?? outstanding;
      final received = asked < 0
          ? 0
          : (asked > outstanding ? outstanding : asked);
      final lost = outstanding - received;
      final prev = receipts[item.id] ?? const TransferLineReceipt();
      receipts[item.id] = prev.copyWith(
        received: prev.received + received,
        lost: prev.lost + lost,
      );
      claims[item] = (received: received, lost: lost);
    }
    if (claims.isEmpty) return TransferReceiveResult.nothingToReceive;

    // Claim first, so a second tap or device finds nothing outstanding. The
    // handover record rides on the same write.
    await _writeReceipts(
      requestId,
      receipts,
      extra: handover != null && transferNeedsHandover(request)
          ? handover.toFields(DateTime.now().toUtc())
          : const {},
    );

    final inLines = <TransferRraLegLine>[];
    var receivedUnits = 0;
    var lostUnits = 0;
    var failedLines = 0;
    for (final entry in claims.entries) {
      final item = entry.key;
      final claim = entry.value;
      if (claim.received == 0) {
        lostUnits += claim.lost;
        continue;
      }
      try {
        final destVariantId = request.destVariants[item.id];
        final dest = destVariantId == null
            ? null
            : await _store.getVariant(id: destVariantId);
        if (dest == null) {
          throw StateError(
            'No receiving item for ${item.name} '
            '(destVariant=$destVariantId)',
          );
        }
        await creditTransferDestination(
          destVariant: dest,
          destinationBranchId: destinationBranchId,
          qty: claim.received,
        );
        receipts[item.id] = receipts[item.id]!.copyWith(destVariantId: dest.id);
        inLines.add(
          TransferRraLegLine(
            itemId: item.id,
            variantId: dest.id,
            qty: claim.received,
            name: item.name,
          ),
        );
        receivedUnits += claim.received;
        lostUnits += claim.lost;
      } catch (e, s) {
        talker.error('Transfer receive failed for ${item.name}', e, s);
        failedLines++;
        final prev = receipts[item.id]!;
        receipts[item.id] = prev.copyWith(
          received: prev.received - claim.received,
          lost: prev.lost - claim.lost,
        );
      }
    }

    await _writeReceipts(requestId, receipts);

    final after = request.copyWithReceipts(receipts);
    final fulfilled = isTransferFullyReceived(after);
    final now = DateTime.now().toUtc();
    if (receivedUnits > 0 || lostUnits > 0) {
      await _store.updateStockRequestFields(
        requestId: requestId,
        fields: {
          'receivedAt': now.toIso8601String(),
          'updatedAt': now.toIso8601String(),
          if (userId != null) 'receivedBy': userId,
          if (fulfilled) ...{
            'status': RequestStatus.fulfilled,
            'customerReceivedOrder': true,
          },
        },
      );
    }

    var rra = BranchTransferRraResult.skipped;
    if (inLines.isNotEmpty) {
      final fresh =
          (await _store.requests(requestId: requestId)).firstOrNull ?? after;
      rra = await reportTransferLeg(
        request: fresh,
        kind: TransferRraLeg.inKind,
        lines: inLines,
      );
    }

    if (receivedUnits > 0 || lostUnits > 0) {
      await _notifySender(
        request: request,
        receivedUnits: receivedUnits,
        lostUnits: lostUnits,
      );
    }

    return TransferReceiveResult(
      receivedUnits: receivedUnits,
      lostUnits: lostUnits,
      failedLines: failedLines,
      fulfilled: fulfilled,
      rra: rra,
    );
  }

  Future<void> _writeReceipts(
    String requestId,
    Map<String, TransferLineReceipt> receipts, {
    Map<String, dynamic> extra = const {},
  }) => _store.updateStockRequestFields(
    requestId: requestId,
    fields: {
      'receipts': {for (final e in receipts.entries) e.key: e.value.toMap()},
      ...extra,
    },
  );

  Future<void> _notifySender({
    required InventoryRequest request,
    required int receivedUnits,
    required int lostUnits,
  }) async {
    final senderBranchId = request.mainBranchId;
    if (senderBranchId == null || senderBranchId.isEmpty) return;
    try {
      final reference = request.id.length > 5
          ? request.id.substring(0, 5)
          : request.id;
      await SmsNotificationService.sendOrderStatusNotification(
        requesterBranchId: senderBranchId,
        orderDetails: lostUnits > 0
            ? FlipperL10n.current.stockTransferSmsReceivedWithLoss(
                reference,
                receivedUnits,
                lostUnits,
              )
            : FlipperL10n.current.stockTransferSmsReceivedRef(reference),
        status: 'received',
      );
    } catch (e) {
      talker.error('Transfer receipt SMS failed: $e');
    }
  }
}
