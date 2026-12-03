import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:meta/meta.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/ebm_helper.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/bulk_desktop_variant_prep.dart'
    show resolveRraPackagingUnitCode;
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_sar_sequence.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import 'package:uuid/uuid.dart';

/// Result of posting one transfer leg (never throws into callers).
class BranchTransferRraResult {
  const BranchTransferRraResult({
    required this.attempted,
    required this.succeeded,
    this.message,
  });

  final bool attempted;
  final bool succeeded;

  /// Short, customer-safe explanation when [succeeded] is false.
  /// Never contains Dio/Socket stack dumps — those stay in talker logs.
  final String? message;

  static const skipped = BranchTransferRraResult(
    attempted: false,
    succeeded: true,
    message: null,
  );
}

/// Maps tax-server / network failures to a short message suitable for UI.
///
/// Full exception text is for logs only ([talker]); do not show [error.toString]
/// to cashiers. A failed leg is kept on the request and re-sent by
/// [retryPendingTransferLegs], so "will retry" is true.
String userFacingBranchTransferRraFailure([Object? error]) {
  const fallback =
      'Stock was saved locally, but tax (EBM) sync failed. '
      'It will retry when the tax server is available.';
  if (error == null) return fallback;

  final text = error.toString().toLowerCase();
  if (text.contains('timeout')) {
    return 'Stock was saved locally, but the tax server timed out. '
        'EBM sync will retry when the server is available.';
  }
  if (text.contains('connection') ||
      text.contains('socket') ||
      text.contains('refused') ||
      text.contains('network') ||
      text.contains('unreachable') ||
      text.contains('failed host lookup')) {
    return 'Stock was saved locally, but the tax server could not be reached. '
        'EBM sync will retry when the server is available.';
  }
  // Already a short RRA business message (e.g. resultMsg) — keep if safe.
  final raw = error.toString().trim();
  if (raw.isNotEmpty &&
      raw.length <= 120 &&
      !raw.toLowerCase().contains('dioexception') &&
      !raw.toLowerCase().contains('socketexception') &&
      !raw.toLowerCase().contains('exception:') &&
      !raw.contains('type=') &&
      !raw.contains('errno')) {
    return 'Stock was saved locally; EBM sync failed: $raw';
  }
  return fallback;
}

/// Whether [branchEbm]'s branch reports its side of a transfer to RRA.
///
/// Each branch posts only its own leg: the sender its `13` when it is on EBM,
/// the receiver its `04` when it is on EBM. A branch off EBM moves stock
/// locally only.
bool branchRequiresTransferRra(Ebm? branchEbm) => branchEbm?.isEbmOn == true;

/// Legs the receiving branch posts (`04`, and `16` taking a duplicate back).
bool isReceiverLeg(String kind) =>
    kind == TransferRraLeg.inKind || kind == TransferRraLeg.reverseKind;

/// The RRA field that holds [kind]'s legs on a `stock_requests` document.
String transferLegField(String kind) =>
    isReceiverLeg(kind) ? 'rraInLegs' : 'rraOutLegs';

/// The legs of [kind]'s side already on [request].
List<TransferRraLeg> transferLegsOf(InventoryRequest request, String kind) =>
    isReceiverLeg(kind) ? request.rraInLegs : request.rraOutLegs;

/// Legs being posted by this app right now, so two sweeps (or a sweep and a
/// Receive) never post the same leg at once on one device. Other devices are
/// kept off by the [TransferRraLeg.posting] lease saved before each post.
final Set<String> _legsInFlight = <String>{};

/// The SAR number an `in` leg links to: the newest out leg that sent any of
/// [itemIds], else the newest out leg, else none.
int? linkedOutSarNo(InventoryRequest request, Iterable<String> itemIds) {
  // A dropped leg never reached RRA, so its SAR links nothing.
  final outs = request.rraOutLegs
      .where((l) => l.status != TransferRraLeg.dropped)
      .toList();
  if (outs.isEmpty) return null;
  final ids = itemIds.toSet();
  for (final leg in outs.reversed) {
    if (leg.lines.any((l) => ids.contains(l.itemId))) return leg.sarNo;
  }
  return outs.last.sarNo;
}

/// Whether [variant] is already registered with RRA under [ebm]'s TIN and
/// branch code: it has an `itemCd`, carries this branch's identity, and was
/// registered (`ebmSynced`).
///
/// A variant cloned at dispatch from another branch keeps the sender's
/// identity (or none, when the sender is off EBM), so it fails this check and
/// is registered at the receiver first.
bool transferVariantRegisteredAt(Variant variant, Ebm ebm) {
  final itemCd = variant.itemCd?.trim();
  return itemCd != null &&
      itemCd.isNotEmpty &&
      variant.ebmSynced == true &&
      variant.tin == ebm.tinNumber &&
      variant.bhfId == ebm.bhfId.trim();
}

/// Registers [variant] with RRA (`saveItems`) under the receiving branch's own
/// TIN and branch code, so the `04` that follows has an item to move. Returns
/// null on success, else the failure message. Stamps the branch identity,
/// generates an `itemCd` when the item has none (a non-EBM sender's item), and
/// persists the variant so a retry skips this step.
Future<String?> registerTransferVariantAtBranch({
  required Variant variant,
  required Ebm ebm,
  required String taxUrl,
  required String branchId,
  @visibleForTesting Future<void> Function(Variant variant)? persistVariant,
}) async {
  applyBranchEbmIdentity(variant, ebm);
  if (variant.itemCd == null || variant.itemCd!.trim().isEmpty) {
    variant.itemCd = await ProxyService.strategy.itemCode(
      countryCode: variant.orgnNatCd?.trim().isNotEmpty == true
          ? variant.orgnNatCd!.trim()
          : 'RW',
      productType: variant.itemTyCd?.trim().isNotEmpty == true
          ? variant.itemTyCd!.trim()
          : '2',
      branchId: branchId,
      packagingUnit: resolveRraPackagingUnitCode(variant.pkgUnitCd),
      quantityUnit: 'CT',
    );
  }
  final resp = await retryTransientRraCall(
    () => ProxyService.tax.saveItem(variation: variant, URI: taxUrl),
  );
  if (resp.resultCd != '000') {
    return resp.resultMsg.isEmpty
        ? 'Item registration failed for ${variant.name}'
        : '${variant.name}: ${resp.resultMsg}';
  }
  variant.ebmSynced = true;
  await (persistVariant?.call(variant) ??
      Repository().upsert<Variant>(variant));
  return null;
}

/// Reserves a SAR number and builds a pending leg for [kind], or null when
/// that side's branch is not on EBM or nothing moved.
///
/// The caller saves the returned leg (pending) **before** posting it, so a
/// crash or failed post leaves a record [retryPendingTransferLegs] can re-send
/// with the same SAR number.
Future<TransferRraLeg?> openTransferRraLeg({
  required InventoryRequest request,
  required String kind,
  required List<TransferRraLegLine> lines,

  /// A fixed id makes the leg idempotent (`in_<batch>`, `rev_<claim>`).
  String? id,

  /// For a reverse leg: the `04` it takes back.
  int? orgSarNo,
  @visibleForTesting Future<Sar> Function(String branchId)? nextBranchSar,
}) async {
  final branchId = isReceiverLeg(kind)
      ? request.subBranchId
      : request.mainBranchId;
  if (branchId == null || branchId.isEmpty) return null;

  final moved = lines.where((l) => l.qty > 0).toList();
  if (moved.isEmpty) return null;

  final ebm = await ProxyService.strategy.ebm(
    branchId: branchId,
    fetchRemote: false,
  );
  if (!branchRequiresTransferRra(ebm)) {
    talker.info(
      'BranchTransferRra: $kind leg skipped, branch $branchId is not on EBM',
    );
    return null;
  }

  final sar =
      await (nextBranchSar?.call(branchId) ??
          incrementAndPersistBranchSar(
            repository: Repository(),
            branchId: branchId,
            ditto: DittoService.instance.dittoInstance,
          ));

  return TransferRraLeg(
    id: id ?? const Uuid().v4(),
    kind: kind,
    branchId: branchId,
    sarNo: sar.sarNo,
    orgSarNo: switch (kind) {
      TransferRraLeg.inKind => linkedOutSarNo(
        request,
        moved.map((l) => l.itemId),
      ),
      TransferRraLeg.reverseKind => orgSarNo,
      _ => null,
    },
    lines: moved,
  );
}

/// Posts [leg] to RRA: `saveStockItems` (`13` out / `04` in) under the posting
/// branch's `bhfId`, then `saveStockMaster` with each item's on-hand at that
/// branch. Returns [leg] marked [TransferRraLeg.synced] or
/// [TransferRraLeg.failed]; never throws.
Future<TransferRraLeg> postTransferRraLeg({
  required InventoryRequest request,
  required TransferRraLeg leg,
  String? businessId,
  @visibleForTesting Future<Ebm?> Function(String businessId)? resolveEbm,
  @visibleForTesting Future<Variant?> Function(String id)? resolveVariant,
  @visibleForTesting Future<void> Function(Variant variant)? persistVariant,
}) async {
  final now = DateTime.now().toUtc();
  TransferRraLeg fail(Object reason) {
    talker.error('BranchTransferRra ${leg.kind} leg ${leg.id} failed: $reason');
    return leg.copyWith(
      status: TransferRraLeg.failed,
      error: userFacingBranchTransferRraFailure(reason),
      attemptedAt: now,
    );
  }

  try {
    final isIn = leg.kind == TransferRraLeg.inKind;
    final isReverse = leg.kind == TransferRraLeg.reverseKind;
    final atReceiver = isIn || isReverse;
    final otherBranchId = atReceiver
        ? request.mainBranchId
        : request.subBranchId;

    final resolvedBusinessId = businessId ?? ProxyService.box.getBusinessId();
    if (resolvedBusinessId == null || resolvedBusinessId.isEmpty) {
      return fail('No business for EBM');
    }
    final businessEbm = await (resolveEbm ?? resolveBusinessEbm)(
      resolvedBusinessId,
    );
    final taxUrl = businessEbm?.taxServerUrl?.trim();
    if (businessEbm == null || taxUrl == null || taxUrl.isEmpty) {
      return fail('EBM setup not found');
    }

    final ownEbm = await ProxyService.strategy.ebm(branchId: leg.branchId);
    final ownBhfId = ownEbm?.bhfId.trim();
    if (ownBhfId == null || ownBhfId.isEmpty) {
      return fail('EBM branch code missing');
    }
    final otherEbm = (otherBranchId == null || otherBranchId.isEmpty)
        ? null
        : await ProxyService.strategy.ebm(
            branchId: otherBranchId,
            fetchRemote: false,
          );
    final otherCode = otherEbm?.bhfId.trim();
    final String? otherBhfId;
    if (atReceiver) {
      // The sender's branch code only when it posted a 13 (it is on EBM);
      // otherwise RRA sees stock arriving from a non-EBM source.
      otherBhfId = branchRequiresTransferRra(otherEbm) ? otherCode : null;
    } else {
      // RRA requires custBhfId on every 13 ("<custBhfId> : required"), even
      // when the receiver is off EBM: send whatever branch code it has.
      if (otherCode == null || otherCode.isEmpty) {
        return fail(
          'The receiving branch has no EBM branch code (bhfId), which RRA '
          'needs to record stock moving out to it.',
        );
      }
      otherBhfId = otherCode;
    }

    Future<Variant?> variantOf(String id) =>
        resolveVariant?.call(id) ??
        ProxyService.getStrategy(Strategy.capella).getVariant(id: id);

    final ownVat = ownEbm?.vatEnabled == true;
    final items = <TransactionItem>[];
    final variants = <Variant>[];
    double totalSupply = 0;
    double totalAmount = 0;
    for (final line in leg.lines) {
      final variant = await variantOf(line.variantId);
      if (variant == null) return fail('Item not found: ${line.name}');
      // The receiver registers each item under its own TIN and branch code
      // before the 04: RRA rejects stock for an item it has never seen there.
      // This is what lets a non-EBM sender (no 13, orgSarNo 0) feed an EBM
      // receiver. Done before the line is built so it carries the new itemCd.
      if (isIn &&
          ownEbm != null &&
          !transferVariantRegisteredAt(variant, ownEbm)) {
        final error = await registerTransferVariantAtBranch(
          variant: variant,
          ebm: ownEbm,
          taxUrl: taxUrl,
          branchId: leg.branchId,
          persistVariant: persistVariant,
        );
        if (error != null) return fail(error);
      }
      final qty = line.qty.toDouble();
      totalSupply += (variant.supplyPrice ?? variant.retailPrice ?? 0) * qty;
      totalAmount += (variant.retailPrice ?? variant.supplyPrice ?? 0) * qty;
      items.add(
        _transferLineItem(
          line.name,
          variant,
          qty,
          leg.branchId,
          vatEnabled: ownVat,
        ),
      );
      variants.add(variant);
    }

    final tin = businessEbm.tinNumber.toString();
    final otherLabel = otherBhfId ?? 'another branch';
    final resp = await retryTransientRraCall(
      () => ProxyService.tax.saveStockItems(
        items: items,
        updateMaster: false,
        tinNumber: tin,
        bhFId: ownBhfId,
        sarTyCd: isIn
            ? StockInOutType.stockMovementIn
            : isReverse
            ? StockInOutType.adjustmentOut
            : StockInOutType.stockMovementOut,
        isStockIn: isIn,
        customerName: isIn
            ? 'Stock received from $otherLabel'
            : isReverse
            ? 'Duplicate receipt from $otherLabel'
            : 'Stock transfer to $otherLabel',
        custTin: tin,
        custBhfId: otherBhfId,
        includeCustomerFields: isIn,
        regTyCd: 'M',
        totalSupplyPrice: totalSupply,
        totalvat: 0,
        totalAmount: totalAmount,
        remark: isIn
            ? 'Stock received from branch $otherLabel'
            : isReverse
            ? 'Duplicate receipt taken back (transfer from $otherLabel)'
            : 'Stock transfer to branch $otherLabel',
        ocrnDt: now,
        sarNo: leg.sarNo.toString(),
        // orgSarNo: an out leg links to itself, an in leg to the out leg, a
        // reverse leg to the in leg it takes back.
        invoiceNumber: atReceiver ? (leg.orgSarNo ?? 0) : leg.sarNo,
        URI: taxUrl,
      ),
    );
    if (resp.resultCd != '000') {
      return fail(
        resp.resultMsg.isEmpty
            ? 'Stock ${leg.kind} to EBM failed'
            : resp.resultMsg,
      );
    }

    // Stock masters with this branch's absolute on-hand, read fresh.
    var mastersOk = true;
    for (final variant in variants) {
      final fresh = await variantOf(variant.id) ?? variant;
      final stock = fresh.stock;
      final qty = (stock?.rsdQty ?? stock?.currentStock)?.toDouble();
      if (qty == null) continue;
      final master = await retryTransientRraCall(
        () => ProxyService.tax.saveStockMaster(
          variant: fresh,
          URI: taxUrl,
          stockMasterQty: qty,
        ),
      );
      if (master.resultCd == '000') {
        if (stock != null) {
          await ProxyService.strategy.updateStock(
            stockId: stock.id,
            ebmSynced: true,
          );
        }
      } else {
        mastersOk = false;
        talker.error(
          'BranchTransferRra master failed: '
          '${master.resultCd} ${master.resultMsg}',
        );
      }
    }
    if (!mastersOk) return fail('EBM stock master sync incomplete');

    return leg.copyWith(status: TransferRraLeg.synced, attemptedAt: now);
  } catch (e, s) {
    talker.error('BranchTransferRra ${leg.kind} leg crashed', e, s);
    return fail(e);
  }
}

/// Writes [leg] into its field on the request (replacing a leg with the same
/// id), re-reading the document first so other legs are kept.
Future<void> saveTransferRraLeg({
  required String requestId,
  required TransferRraLeg leg,
}) async {
  final capella = ProxyService.getStrategy(Strategy.capella);
  final current = (await capella.requests(requestId: requestId)).firstOrNull;
  final legs = current == null
      ? <TransferRraLeg>[]
      : List.of(transferLegsOf(current, leg.kind));
  final at = legs.indexWhere((l) => l.id == leg.id);
  if (at >= 0) {
    legs[at] = leg;
  } else {
    legs.add(leg);
  }
  await capella.updateStockRequestFields(
    requestId: requestId,
    fields: {
      transferLegField(leg.kind): [for (final l in legs) l.toMap()],
    },
  );
}

/// Posts [leg] unless another post of it is under way, here (in-process) or
/// on another device (a [TransferRraLeg.posting] lease). The lease is saved
/// before posting; the outcome replaces it. Returns the leg as it now stands.
Future<TransferRraLeg> _postGuarded({
  required InventoryRequest request,
  required TransferRraLeg leg,
  String? businessId,
  Future<Ebm?> Function(String businessId)? resolveEbm,
  Future<Variant?> Function(String id)? resolveVariant,
}) async {
  if (leg.isDone) return leg;
  final now = DateTime.now().toUtc();
  if (leg.isLeased(now) || !_legsInFlight.add(leg.id)) return leg;
  try {
    // Post what is stored now, not the caller's copy: lines may have been
    // taken out of it ([trimUnpostedTransferLeg]) since that was read.
    final stored = await _storedLeg(request.id, leg) ?? leg;
    if (stored.isDone || stored.isLeased(now)) return stored;
    leg = stored;
    await saveTransferRraLeg(
      requestId: request.id,
      leg: leg.copyWith(status: TransferRraLeg.posting, attemptedAt: now),
    );
    final posted = await postTransferRraLeg(
      request: request,
      leg: leg,
      businessId: businessId,
      resolveEbm: resolveEbm,
      resolveVariant: resolveVariant,
    );
    await saveTransferRraLeg(requestId: request.id, leg: posted);
    return posted;
  } finally {
    _legsInFlight.remove(leg.id);
  }
}

/// [leg] as it is stored on the request now, or null if it is not stored.
Future<TransferRraLeg?> _storedLeg(String requestId, TransferRraLeg leg) async {
  final current = (await ProxyService.getStrategy(
    Strategy.capella,
  ).requests(requestId: requestId)).firstOrNull;
  if (current == null) return null;
  return transferLegsOf(
    current,
    leg.kind,
  ).where((l) => l.id == leg.id).firstOrNull;
}

/// Takes [qty] of [itemId] out of the unposted leg [legId], so RRA never
/// hears of units that were taken back before the leg went out. A leg left
/// with no lines is marked [TransferRraLeg.dropped] (its SAR number is never
/// used).
///
/// Returns false when it cannot be done now: the leg is being posted (here or
/// under another device's lease) or has already reached RRA. The caller tries
/// again later, and for a posted leg sends a `16` instead.
Future<bool> trimUnpostedTransferLeg({
  required String requestId,
  required String kind,
  required String legId,
  required String itemId,
  required int qty,
}) async {
  if (!_legsInFlight.add(legId)) return false;
  try {
    final current = (await ProxyService.getStrategy(
      Strategy.capella,
    ).requests(requestId: requestId)).firstOrNull;
    if (current == null) return true;
    final leg = transferLegsOf(
      current,
      kind,
    ).where((l) => l.id == legId).firstOrNull;
    if (leg == null || leg.status == TransferRraLeg.dropped) return true;
    if (leg.isSynced || leg.isLeased(DateTime.now().toUtc())) return false;
    final lines = <TransferRraLegLine>[];
    var left = qty;
    for (final line in leg.lines) {
      if (line.itemId != itemId || left == 0) {
        lines.add(line);
        continue;
      }
      final take = line.qty < left ? line.qty : left;
      left -= take;
      if (line.qty - take > 0) {
        lines.add(
          TransferRraLegLine(
            itemId: line.itemId,
            variantId: line.variantId,
            qty: line.qty - take,
            name: line.name,
          ),
        );
      }
    }
    await saveTransferRraLeg(
      requestId: requestId,
      leg: leg.copyWith(
        lines: lines,
        status: lines.isEmpty ? TransferRraLeg.dropped : leg.status,
        error: leg.error,
      ),
    );
    return true;
  } finally {
    _legsInFlight.remove(legId);
  }
}

/// Opens, saves and posts one leg. Returns [BranchTransferRraResult.skipped]
/// when this side is not on EBM.
///
/// With an [id] it is idempotent: a leg with that id already on the request
/// is posted again if it has not gone through, never opened twice. A leg
/// skipped because its branch is off EBM is recorded once as
/// [TransferRraLeg.dropped] (no SAR reserved, no lines), so the receipt sweep
/// stops asking on every Orders open, and goods received while off EBM are
/// never posted as late `04`s should the branch go on EBM later.
Future<BranchTransferRraResult> reportTransferLeg({
  required InventoryRequest request,
  required String kind,
  required List<TransferRraLegLine> lines,
  String? id,
  int? orgSarNo,
}) async {
  try {
    final existing = id == null
        ? null
        : transferLegsOf(request, kind).where((l) => l.id == id).firstOrNull;
    if (existing?.status == TransferRraLeg.dropped) {
      return BranchTransferRraResult.skipped;
    }
    final leg =
        existing ??
        await openTransferRraLeg(
          request: request,
          kind: kind,
          lines: lines,
          id: id,
          orgSarNo: orgSarNo,
        );
    if (leg == null) {
      if (id != null) {
        await _recordLegOffEbm(request: request, kind: kind, id: id);
      }
      return BranchTransferRraResult.skipped;
    }
    if (existing == null) {
      await saveTransferRraLeg(requestId: request.id, leg: leg);
    }

    final posted = await _postGuarded(request: request, leg: leg);
    return BranchTransferRraResult(
      attempted: true,
      succeeded: posted.isSynced,
      message: posted.isSynced || posted.status == TransferRraLeg.posting
          ? null
          : posted.error,
    );
  } catch (e, s) {
    talker.error('BranchTransferRra $kind report failed', e, s);
    return BranchTransferRraResult(
      attempted: true,
      succeeded: false,
      message: userFacingBranchTransferRraFailure(e),
    );
  }
}

/// How long [_recordLegOffEbm] waits for the server's EBM row.
@visibleForTesting
Duration transferEbmConfirmTimeout = const Duration(seconds: 5);

/// Saves leg [id] as [TransferRraLeg.dropped] when its branch's EBM row is
/// known and off, here and on the server. An unknown row (not synced to this
/// device yet) records nothing: the next sweep asks again rather than lose a
/// real `04`. The local row can be stale (the branch went on EBM on another
/// device), so "off" is confirmed with one server-only read
/// ([serverBranchEbmOn]) before the drop; a failed, slow or empty read drops
/// nothing. Once dropped, the leg is never asked
/// about again, so that read happens once per leg.
Future<void> _recordLegOffEbm({
  required InventoryRequest request,
  required String kind,
  required String id,
}) async {
  final branchId = isReceiverLeg(kind)
      ? request.subBranchId
      : request.mainBranchId;
  if (branchId == null || branchId.isEmpty) return;
  final ebm = await ProxyService.strategy.ebm(
    branchId: branchId,
    fetchRemote: false,
  );
  if (ebm == null || branchRequiresTransferRra(ebm)) return;
  // Only the server's answer counts: `ebm(fetchRemote: true)` falls back to
  // the same cache when Supabase fails or has no row.
  final bool? serverOn;
  try {
    serverOn = await serverBranchEbmOn(
      branchId,
    ).timeout(transferEbmConfirmTimeout);
  } catch (e) {
    talker.info('BranchTransferRra: $kind leg $id kept open, EBM unconfirmed');
    return;
  }
  if (serverOn != false) return;

  // The read above can take seconds: another sweep may have opened, stored
  // or posted this leg meanwhile (the branch went on EBM). Re-read and write
  // the drop only if no leg with this id exists, in one step.
  if (!_legsInFlight.add(id)) return;
  try {
    final capella = ProxyService.getStrategy(Strategy.capella);
    final current = (await capella.requests(requestId: request.id)).firstOrNull;
    if (current == null) return;
    final legs = transferLegsOf(current, kind);
    if (legs.any((l) => l.id == id)) return;
    final dropped = TransferRraLeg(
      id: id,
      kind: kind,
      branchId: branchId,
      sarNo: 0,
      lines: const [],
      status: TransferRraLeg.dropped,
      error: 'Branch not on EBM',
    );
    await capella.updateStockRequestFields(
      requestId: request.id,
      fields: {
        transferLegField(kind): [
          for (final l in [...legs, dropped]) l.toMap(),
        ],
      },
    );
  } finally {
    _legsInFlight.remove(id);
  }
}

/// The branch's EBM switch as the server holds it: true on, false off, null
/// when the server has no row. Never reads a cache; throws when Supabase
/// cannot be reached.
@visibleForTesting
Future<bool?> Function(String branchId) serverBranchEbmOn =
    _supabaseBranchEbmOn;

Future<bool?> _supabaseBranchEbmOn(String branchId) async {
  final row = await Supabase.instance.client
      .from('ebms')
      .select('ebm_enabled, vat_enabled')
      .eq('branch_id', branchId)
      .limit(1)
      .maybeSingle();
  return row == null ? null : ebmOnFromDoc(row);
}

/// Re-posts this branch's legs that never reached RRA (pending or failed),
/// with their stored SAR numbers. Out legs are re-sent by the sender, in and
/// reverse legs by the receiver. A leg another sweep is posting (its lease has
/// not run out) is left alone. Returns how many legs are synced now.
///
/// [requests] limits the sweep to those (a "Retry EBM sync" button on one
/// request); by default it covers this branch's recent requests.
Future<int> retryPendingTransferLegs({
  required String branchId,
  List<InventoryRequest>? requests,
  String? businessId,
  @visibleForTesting Future<Ebm?> Function(String businessId)? resolveEbm,
  @visibleForTesting Future<Variant?> Function(String id)? resolveVariant,
}) async {
  var synced = 0;
  try {
    final list =
        requests ??
        await ProxyService.getStrategy(
          Strategy.capella,
        ).stockRequestsForBranch(branchId: branchId);
    for (final request in list) {
      for (final leg in [...request.rraOutLegs, ...request.rraInLegs]) {
        if (leg.isDone || leg.branchId != branchId) continue;
        final posted = await _postGuarded(
          request: request,
          leg: leg,
          businessId: businessId,
          resolveEbm: resolveEbm,
          resolveVariant: resolveVariant,
        );
        if (posted.isSynced) synced++;
      }
    }
  } catch (e, s) {
    talker.error('BranchTransferRra retry sweep failed', e, s);
  }
  return synced;
}

/// One `saveStockItems` line for [variant] at [branchId], moving [qty] units.
/// [vatEnabled] is that branch's VAT registration, for a line with no code.
TransactionItem _transferLineItem(
  String name,
  Variant variant,
  double qty,
  String branchId, {
  required bool vatEnabled,
}) {
  final unitSupply = (variant.supplyPrice ?? variant.retailPrice ?? 0)
      .toDouble();
  final unitRetail = (variant.retailPrice ?? variant.supplyPrice ?? 0)
      .toDouble();
  final taxTyCd = taxTyCdOrDefault(variant.taxTyCd, vatEnabled: vatEnabled);
  return TransactionItem(
    name: name,
    qty: qty,
    price: unitRetail,
    discount: 0,
    prc: unitRetail,
    supplyPrice: unitSupply,
    ttCatCd: taxTyCd,
    taxTyCd: taxTyCd,
    itemCd: variant.itemCd,
    itemClsCd: variant.itemClsCd,
    itemNm: variant.name,
    itemTyCd: variant.itemTyCd,
    qtyUnitCd: variant.qtyUnitCd ?? 'U',
    pkgUnitCd: variant.pkgUnitCd ?? 'NT',
    variantId: variant.id,
    branchId: branchId,
  );
}

/// Any EBM-on row for the business (shared tin / tax URL).
Future<Ebm?> resolveBusinessEbm(String businessId) async {
  try {
    final repo = Repository();
    final fetched = await repo.get<Ebm>(
      query: Query(where: [Where('businessId').isExactly(businessId)]),
      policy: OfflineFirstGetPolicy.localOnly,
    );
    for (final e in fetched) {
      final url = e.taxServerUrl?.trim();
      if (e.isEbmOn && url != null && url.isNotEmpty) {
        return e;
      }
    }

    final ditto = DittoService.instance.dittoInstance;
    if (ditto == null) return null;
    final result = await ditto.store.execute(
      'SELECT * FROM ebms WHERE businessId = :businessId',
      arguments: {'businessId': businessId},
    );
    for (final item in result.items) {
      final map = Map<String, dynamic>.from(item.value);
      final url = (map['taxServerUrl'] ?? map['tax_server_url'])?.toString();
      if (ebmOnFromDoc(map) && url != null && url.trim().isNotEmpty) {
        return Ebm(
          id: map['_id']?.toString() ?? map['id']?.toString(),
          bhfId: (map['bhfId'] ?? map['bhf_id'] ?? '').toString(),
          tinNumber:
              (map['tinNumber'] ?? map['tin_number'] as num?)?.toInt() ?? 0,
          dvcSrlNo: (map['dvcSrlNo'] ?? map['dvc_srl_no'] ?? '').toString(),
          taxServerUrl: url.trim(),
          businessId: businessId,
          branchId: (map['branchId'] ?? map['branch_id'] ?? '').toString(),
          vatEnabled: (map['vatEnabled'] ?? map['vat_enabled']) == true,
          ebmEnabled: true,
          mrc: (map['mrc'] ?? '').toString(),
        );
      }
    }
  } catch (e, s) {
    talker.error('resolveBusinessEbm failed', e, s);
  }
  return null;
}
