import 'dart:async';

import 'package:flipper_dashboard/utils/branch_transfer_stock.dart';
import 'package:flipper_dashboard/utils/transfer_destination_variant.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/sale_device_id.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:uuid/uuid.dart';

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

  /// Lines whose stock was not added yet. Their claim stays and the Orders
  /// sweep ([StockTransferReceiveLogic.finishTransferReceipts]) adds it.
  final int failedLines;
  final bool fulfilled;
  final BranchTransferRraResult rra;

  bool get didAnything => receivedUnits > 0 || lostUnits > 0;
}

/// A fresh claim / batch id: a UUID without dashes, safe as a field name.
String _newKey() => const Uuid().v4().replaceAll('-', '');

/// The receiving branch confirms what arrived from a transfer.
///
/// Only what arrived goes into this branch's stock and RRA (`04`). Units sent
/// but not received are recorded as lost in transit; the sender's stock is
/// not given back.
///
/// Each Receive writes one claim field per line (`rc_<id>`, see
/// [TransferReceiptClaim]) and then credits it, marking the claim credited.
/// - On this device, Receives of one transfer run one after another, each on a
///   fresh read, so a double tap or the card and the detail pane at once add
///   nothing the second time.
/// - Two devices that receive the same units while out of sync both claim
///   (their fields merge rather than overwrite). Each device later finds its
///   own claim was the second one ([duplicateTransferClaims]) and takes it
///   back: stock and, if it reached RRA, a `16` leg. Ditto has no cross-device
///   lock to stop the second claim offline; this makes it converge instead.
/// - A credit cut short (app killed after the claim) is finished by the sweep.
mixin StockTransferReceiveLogic {
  /// The transfer store. Hosts pass their own (e.g. `BranchServices.strategy`)
  /// rather than this mixin reaching for the service locator.
  DatabaseSyncInterface get transferStore;

  DatabaseSyncInterface? _pinnedStore;

  /// [transferStore], read once and kept. A widget host reads it through
  /// `ref`, which throws once the widget is unmounted, and a Receive keeps
  /// writing after its row leaves the Orders list (the status changes under
  /// it). Read lazily, that failed the stock credit half way.
  DatabaseSyncInterface get _db => _pinnedStore ??= transferStore;

  /// Reads [transferStore] now, before the first await, while the host is
  /// still mounted.
  void _pinStore() => _pinnedStore ??= transferStore;

  /// This device's stable id; only the device that wrote a claim changes it.
  Future<String> transferDeviceId() => resolveSaleDeviceId();

  static final Map<String, Future<void>> _running = {};

  /// Claims whose units reached stock but whose credited save failed, by
  /// claim id. Only the save is left: [_credit] saves them again and never
  /// adds their units a second time.
  ///
  /// In memory only (#1013): if the app is killed before the save goes
  /// through, the stored claim is still uncredited and the next sweep adds
  /// its units again. Closing that needs a credit marker written with the
  /// stock increment itself.
  static final Map<String, TransferReceiptClaim> _landed = {};

  /// Runs [body] after any Receive or sweep of [requestId] already running on
  /// this device.
  static Future<T> _oneAtATime<T>(
    String requestId,
    Future<T> Function() body,
  ) async {
    final before = _running[requestId];
    final done = Completer<void>();
    _running[requestId] = done.future;
    try {
      if (before != null) await before;
      return await body();
    } finally {
      done.complete();
      if (identical(_running[requestId], done.future)) {
        _running.remove(requestId);
      }
    }
  }

  /// Receives [requestId]. [receivedByItemId] holds what arrived per line;
  /// a line left out counts as fully arrived. Each line is clamped to what is
  /// still outstanding on a fresh read.
  Future<TransferReceiveResult> receiveTransfer({
    required String requestId,
    Map<String, int> receivedByItemId = const {},
    String? userId,

    /// Required when a driver carried it: the driver's code (checked again
    /// here, not only on screen) or a manager's recorded skip.
    TransferHandoverProof? handover,
  }) {
    _pinStore();
    return _oneAtATime(
      requestId,
      () => _receive(requestId, receivedByItemId, userId, handover),
    );
  }

  Future<TransferReceiveResult> _receive(
    String requestId,
    Map<String, int> receivedByItemId,
    String? userId,
    TransferHandoverProof? handover,
  ) async {
    final request = await _read(requestId);
    if (request == null) throw StateError('Transfer $requestId not found');
    final needsHandover = transferNeedsHandover(request);
    if (needsHandover && !handoverProofHolds(request, handover)) {
      throw HandoverRequiredException(requestId);
    }
    final destinationBranchId = request.subBranchId;
    if (destinationBranchId == null || destinationBranchId.isEmpty) {
      throw StateError('Transfer $requestId has no receiving branch');
    }

    final device = await transferDeviceId();
    final batch = _newKey();
    final now = DateTime.now().toUtc();
    final claims = <TransferReceiptClaim>[];
    for (final item in request.transactionItems ?? const <TransactionItem>[]) {
      final outstanding = transferOutstanding(request, item);
      if (outstanding <= 0) continue;
      final asked = receivedByItemId[item.id] ?? outstanding;
      final received = asked < 0
          ? 0
          : (asked > outstanding ? outstanding : asked);
      claims.add(
        TransferReceiptClaim(
          id: _newKey(),
          lineId: item.id,
          received: received,
          lost: outstanding - received,
          device: device,
          batch: batch,
          at: now,
          // Nothing to add when nothing arrived.
          credited: received == 0,
        ),
      );
    }
    if (claims.isEmpty) return TransferReceiveResult.nothingToReceive;

    // Claim first: one field per claim, so this never overwrites another
    // device's receive.
    await _db.updateStockRequestFields(
      requestId: requestId,
      fields: {
        for (final c in claims) c.field: c.toMap(),
        // The handover record rides on the claim write.
        if (needsHandover) ...handover!.toFields(now),
      },
    );

    final settled = await _credit(request, claims);
    final receivedUnits = settled
        .where((c) => c.credited)
        .fold(0, (sum, c) => sum + c.received);
    final lostUnits = claims.fold(0, (sum, c) => sum + c.lost);
    // Not done: lines whose units are not in yet, and lines whose units are
    // in but whose credited record is not saved (the sweep saves it). The
    // latter still count as received: their stock did go up.
    final failedLines = settled
        .where(
          (c) => (!c.credited && c.received > 0) || _landed.containsKey(c.id),
        )
        .length;

    final after = await _read(requestId) ?? request;
    final fulfilled = isTransferFullyReceived(after);
    await _db.updateStockRequestFields(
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

    final rra = await _reportBatch(after, batch);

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

  /// Adds each uncredited claim's units to the receiving branch's stock. The
  /// claim is saved credited (with its stock id) the moment the units land,
  /// before anything else can fail, so the sweep never adds them twice.
  /// Pointing the variant at that stock is a separate step ([_link]) the
  /// sweep finishes if it did not happen. A claim whose receiving item is
  /// missing is voided; any other failure before the units land leaves it for
  /// the sweep.
  Future<List<TransferReceiptClaim>> _credit(
    InventoryRequest request,
    List<TransferReceiptClaim> claims,
  ) async {
    final out = <TransferReceiptClaim>[];
    for (final claim in claims) {
      if (claim.credited || claim.voided || claim.received == 0) {
        _landed.remove(claim.id);
        out.add(claim);
        continue;
      }
      final landed = _landed[claim.id];
      if (landed != null) {
        out.add(await _saveLanded(request.id, landed));
        continue;
      }
      final destVariantId = request.destVariants[claim.lineId];
      final dest = destVariantId == null
          ? null
          : await _db.getVariant(id: destVariantId);
      if (dest == null) {
        talker.error(
          'Transfer ${request.id}: no receiving item for line '
          '${claim.lineId} (destVariant=$destVariantId); claim voided',
        );
        final voided = claim.copyWith(voided: true);
        await _save(request.id, voided);
        out.add(voided);
        continue;
      }
      var current = claim;
      try {
        final stock = await applyDestinationStockDelta(
          destVariant: dest,
          destinationBranchId: request.subBranchId!,
          approvedQuantity: claim.received,
          onApplied: (stockId) async {
            current = claim.copyWith(
              credited: true,
              stockId: stockId,
              destVariantId: dest.id,
            );
            // Noted before the save: if the save fails, the units are in
            // and a retry must only save, never add them again.
            _landed[claim.id] = current;
            await _save(request.id, current);
            _landed.remove(claim.id);
          },
        );
        current = await _link(request.id, current, dest, stock: stock);
      } catch (e, s) {
        // Before the units landed: left uncredited for the sweep. After: the
        // claim is already credited and only the link is left to do.
        talker.error('Transfer credit failed for line ${claim.lineId}', e, s);
      }
      out.add(current);
    }
    return out;
  }

  /// Saves a [landed] claim as credited. Its units are already in stock, so
  /// it counts as credited even when the save fails again (kept for the next
  /// try).
  Future<TransferReceiptClaim> _saveLanded(
    String requestId,
    TransferReceiptClaim landed,
  ) async {
    try {
      await _save(requestId, landed);
      _landed.remove(landed.id);
    } catch (e, s) {
      talker.error('Transfer credit save failed for ${landed.lineId}', e, s);
    }
    return landed;
  }

  /// Points the receiving variant at [claim]'s stock and marks it linked.
  /// Never throws; an unlinked claim is tried again by the sweep.
  Future<TransferReceiptClaim> _link(
    String requestId,
    TransferReceiptClaim claim,
    Variant? dest, {
    Stock? stock,
  }) async {
    if (!claim.credited || claim.linked) return claim;
    try {
      final variantId = claim.destVariantId;
      final variant =
          dest ??
          (variantId == null ? null : await _db.getVariant(id: variantId));
      if (variant == null) return claim;
      await linkTransferDestination(
        destVariant: variant,
        stock: stock,
        stockId: claim.stockId,
      );
      final linked = claim.copyWith(linked: true);
      await _save(requestId, linked);
      return linked;
    } catch (e, s) {
      talker.error('Transfer link failed for line ${claim.lineId}', e, s);
      return claim;
    }
  }

  /// Posts the RRA `04` for [batch]'s credited claims (`in_<batch>`, so a
  /// retry never opens a second leg).
  Future<BranchTransferRraResult> _reportBatch(
    InventoryRequest request,
    String batch,
  ) async {
    final lines = [
      for (final c in request.receiptClaims)
        if (c.batch == batch && c.credited && !c.voided && c.received > 0)
          TransferRraLegLine(
            itemId: c.lineId,
            variantId: c.destVariantId ?? '',
            qty: c.received,
            name: _lineName(request, c.lineId),
          ),
    ];
    if (lines.isEmpty) return BranchTransferRraResult.skipped;
    return reportTransferLeg(
      request: request,
      kind: TransferRraLeg.inKind,
      lines: lines,
      id: 'in_$batch',
    );
  }

  /// Finishes this device's receives at [branchId] (run when Orders opens):
  /// takes back claims another device's earlier claim already covered, adds
  /// credits a receive did not finish, links the stock, takes taken-back units
  /// out of RRA and posts any `04` not yet opened. Only this device's own
  /// claims are touched. Never throws.
  Future<void> finishTransferReceipts({required String branchId}) async {
    try {
      // Still before the first await; inside the try because the lookup
      // itself can fail (no store registered yet), and Orders starts this
      // sweep unawaited from a build effect.
      _pinStore();
      final device = await transferDeviceId();
      final requests = await _db.stockRequestsForBranch(branchId: branchId);
      for (final listed in requests) {
        if (listed.subBranchId != branchId) continue;
        if (!listed.receiptClaims.any((c) => c.device == device)) continue;
        await _oneAtATime(listed.id, () => _finish(listed.id, device));
      }
    } catch (e, s) {
      talker.error('Transfer receipt sweep failed', e, s);
    }
  }

  Future<void> _finish(String requestId, String device) async {
    var request = await _read(requestId);
    if (request == null) return;

    for (final dup in duplicateTransferClaims(request)) {
      if (dup.device != device) continue;
      await _takeBack(request, dup);
    }

    request = await _read(requestId) ?? request;
    for (final claim in request.receiptClaims) {
      if (claim.device == device && claim.voided && !claim.rraSettled) {
        await _settleRra(request, claim);
      }
    }

    request = await _read(requestId) ?? request;
    final mine = request.receiptClaims
        .where((c) => c.device == device && !c.voided)
        .toList();
    await _credit(request, mine.where((c) => !c.credited).toList());
    for (final claim in mine.where((c) => c.credited && !c.linked)) {
      await _link(request.id, claim, null);
    }

    request = await _read(requestId) ?? request;
    final batches = {
      for (final c in request.receiptClaims)
        if (c.device == device && c.credited && !c.voided && c.received > 0)
          c.batch,
    };
    for (final batch in batches) {
      final legId = 'in_$batch';
      if (request.rraInLegs.any((l) => l.id == legId)) continue;
      await _reportBatch(request, batch);
    }
  }

  /// This device's [claim] came second: undo it. The units come out and the
  /// claim is saved voided straight after, so the debit never runs twice;
  /// RRA is settled as its own step ([_settleRra]), retried by the sweep.
  Future<void> _takeBack(
    InventoryRequest request,
    TransferReceiptClaim stored,
  ) async {
    // Landed but its credited save failed: the units are in stock all the
    // same, so they come out like any credited claim's.
    final claim = _landed[stored.id] ?? stored;
    final counted = claim.credited && claim.received > 0;
    if (counted) {
      final destId = claim.destVariantId ?? request.destVariants[claim.lineId];
      final dest = claim.stockId != null || destId == null
          ? null
          : await _db.getVariant(id: destId);
      if (claim.stockId == null && dest == null) return; // next sweep
      await debitTransferDestination(
        qty: claim.received,
        stockId: claim.stockId,
        destVariant: dest,
      );
    }
    final voided = claim.copyWith(voided: true, rraSettled: !counted);
    await _save(request.id, voided);
    _landed.remove(claim.id);
    talker.warning(
      'Transfer ${request.id}: duplicate receive of line ${claim.lineId} '
      '(${claim.received}) taken back on this device',
    );
    if (counted) await _settleRra(request, voided);
  }

  /// Takes a voided [claim]'s units out of RRA. Its `04` still unposted: the
  /// line is trimmed from it (or the leg dropped). Already posted: a `16`
  /// (`rev_<claim>`) goes out. Being posted right now: left for the next
  /// sweep.
  Future<void> _settleRra(
    InventoryRequest request,
    TransferReceiptClaim claim,
  ) async {
    final legId = 'in_${claim.batch}';
    final inLeg = request.rraInLegs.where((l) => l.id == legId).firstOrNull;
    var settled = true;
    // A claim whose credited save failed is left out of its batch's 04: there
    // is nothing at RRA to take back.
    final reported = inLeg?.lines.any((l) => l.itemId == claim.lineId) ?? false;
    if (inLeg != null && !reported) {
      settled = true;
    } else if (inLeg != null && inLeg.isSynced) {
      final reverseId = 'rev_${claim.id}';
      final result = await reportTransferLeg(
        request: request,
        kind: TransferRraLeg.reverseKind,
        id: reverseId,
        orgSarNo: inLeg.sarNo,
        lines: [
          TransferRraLegLine(
            itemId: claim.lineId,
            variantId: claim.destVariantId ?? '',
            qty: claim.received,
            name: _lineName(request, claim.lineId),
          ),
        ],
      );
      // Settled once the 16 is saved: retryPendingTransferLegs re-sends it.
      final after = await _read(request.id);
      settled =
          !result.attempted ||
          (after?.rraInLegs.any((l) => l.id == reverseId) ?? false);
    } else if (inLeg != null) {
      settled = await trimUnpostedTransferLeg(
        requestId: request.id,
        kind: TransferRraLeg.inKind,
        legId: legId,
        itemId: claim.lineId,
        qty: claim.received,
      );
    }
    if (settled) await _save(request.id, claim.copyWith(rraSettled: true));
  }

  Future<InventoryRequest?> _read(String requestId) async =>
      (await _db.requests(requestId: requestId)).firstOrNull;

  Future<void> _save(String requestId, TransferReceiptClaim claim) =>
      _db.updateStockRequestFields(
        requestId: requestId,
        fields: {claim.field: claim.toMap()},
      );

  String _lineName(InventoryRequest request, String lineId) =>
      (request.transactionItems ?? const <TransactionItem>[])
          .where((i) => i.id == lineId)
          .firstOrNull
          ?.name ??
      '';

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

/// Runs [StockTransferReceiveLogic.finishTransferReceipts] outside a widget.
/// The store is read when the sweep runs, not when the sweeper is made.
class TransferReceiptSweeper with StockTransferReceiveLogic {
  TransferReceiptSweeper(this._store);

  final DatabaseSyncInterface Function() _store;

  @override
  DatabaseSyncInterface get transferStore => _store();
}
