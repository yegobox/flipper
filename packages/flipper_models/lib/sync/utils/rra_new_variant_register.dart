import 'dart:async';
import 'dart:math' show Random;

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/services/hotel_rra_capability.dart';
import 'package:flipper_models/sync/utils/branch_ebm_identity.dart';

export 'package:flipper_models/sync/utils/branch_ebm_identity.dart'
    show applyBranchEbmIdentity;
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flipper_models/sync/utils/rra_sar_sequence.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart'
    show pickTaxServerUrl, vsdcIsRemote;
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/models/transactionItemUtil.dart';
import 'package:supabase_models/brick/repository.dart';

const _rraRetryAttempts = 3;
const _rraRetryBaseDelay = Duration(seconds: 2);

/// True when [saveItems] succeeded locally but stock/master steps did not finish.
bool rraItemsRegisteredLocally(Variant variant) {
  return variant.ebmSynced != true &&
      variant.stockSynchronized == false &&
      variant.itemCd != null &&
      variant.itemCd!.trim().isNotEmpty;
}

bool isTransientRraNetworkError(Object error) {
  final message = error.toString().toLowerCase();
  return message.contains('timeout') ||
      message.contains('connection') ||
      message.contains('socket') ||
      message.contains('network') ||
      message.contains('unexpected error occurred');
}

Future<T> retryTransientRraCall<T>(Future<T> Function() action) async {
  Object? lastError;
  for (var attempt = 0; attempt < _rraRetryAttempts; attempt++) {
    try {
      return await action();
    } catch (error) {
      lastError = error;
      final isLastAttempt = attempt == _rraRetryAttempts - 1;
      if (!isTransientRraNetworkError(error) || isLastAttempt) {
        rethrow;
      }
      await Future<void>.delayed(_rraRetryBaseDelay * (attempt + 1));
    }
  }
  throw lastError ?? Exception('RRA call failed');
}

void _mirrorRraProgress(Variant source, Variant target) {
  target.ebmSynced = source.ebmSynced;
  target.stockSynchronized = source.stockSynchronized;
  target.itemCd = source.itemCd;
  target.tin = source.tin;
  target.bhfId = source.bhfId;
  target.qty = source.qty;
  target.rsdQty = source.rsdQty;
  target.rraRegState = source.rraRegState;
  target.rraOpeningQty = source.rraOpeningQty;
  target.rraSarNo = source.rraSarNo;
}

TaxApi _defaultTax() => ProxyService.tax;

/// What a background resume needs from the app, so a test can hand in fakes.
/// [RraRegisterDeps.fromServices] is the app's wiring.
class RraRegisterDeps {
  RraRegisterDeps({
    required this.tax,
    required this.repository,
    required this.store,
    required this.loadEbm,
    required this.getVariant,
    required this.getStock,
    required this.currentBranchId,
    this.ditto,
    Future<bool> Function(String branchId)? supports,
  }) : supports = supports ?? HotelRraCapability.supports;

  factory RraRegisterDeps.fromServices({Repository? repository, Ditto? ditto}) {
    DatabaseSyncInterface capella() =>
        ProxyService.getStrategy(Strategy.capella);
    final local = ditto ?? DittoService.instance.dittoInstance;
    return RraRegisterDeps(
      tax: _defaultTax(),
      repository: repository ?? Repository(),
      ditto: local,
      store: DittoRraRegStateStore(local),
      loadEbm: (branchId) =>
          capella().ebm(branchId: branchId, fetchRemote: false),
      getVariant: (id) => capella().getVariant(id: id),
      getStock: (id) => capella().getStockById(id: id),
      currentBranchId: () => ProxyService.box.getBranchId(),
    );
  }

  final TaxApi tax;
  final Repository repository;
  final RraRegStateStore store;

  /// Where the branch SAR sequence is read from.
  final Ditto? ditto;

  /// The branch's cached EBM row; never waits on Supabase.
  final Future<Ebm?> Function(String branchId) loadEbm;
  final Future<Variant?> Function(String id) getVariant;
  final Future<Stock?> Function(String id) getStock;
  final String? Function() currentBranchId;

  /// Whether the branch files with RRA (cached EBM/TIN/bhfId check).
  final Future<bool> Function(String branchId) supports;
}

/// How the app builds [RraRegisterDeps] when a caller passes none.
@visibleForTesting
RraRegisterDeps Function() rraDefaultDeps = RraRegisterDeps.fromServices;

/// The app's [RraRegisterDeps], for callers outside this file.
RraRegisterDeps rraRegisterDeps() => rraDefaultDeps();

// --- one registration per variant at a time --------------------------------

final Map<String, Future<void>> _rraVariantLocks = {};

/// Runs [body] while no other registration of [variantId] runs. Save and Pay
/// wait their turn (and then find the work done); the background jobs pass
/// [skipIfBusy] and get null back instead of waiting.
Future<T?> withRraVariantLock<T>(
  String variantId,
  Future<T> Function() body, {
  bool skipIfBusy = false,
}) async {
  final previous = _rraVariantLocks[variantId];
  if (previous != null && skipIfBusy) return null;
  final released = Completer<void>();
  _rraVariantLocks[variantId] = released.future;
  try {
    if (previous != null) await previous;
    return await body();
  } finally {
    if (identical(_rraVariantLocks[variantId], released.future)) {
      _rraVariantLocks.remove(variantId);
    }
    released.complete();
  }
}

@visibleForTesting
bool rraVariantBusy(String variantId) =>
    _rraVariantLocks.containsKey(variantId);

// --- SAR numbers, one at a time --------------------------------------------

/// Takes the branch's next SAR. Replaceable so a test can watch the order.
@visibleForTesting
Future<Sar> Function({
  required Repository repository,
  required String branchId,
  Ditto? ditto,
})
rraSarAllocator = incrementAndPersistBranchSar;

Future<void> _sarQueue = Future<void>.value();

/// The last SAR this till handed out, per branch.
final Map<String, int> _lastSarNo = {};

/// `addVariant` registers variants in parallel, and the branch SAR is read,
/// bumped and written back: two at once would take the same number. Queuing
/// is not enough on its own: the allocator's write reaches Ditto only after
/// it returns (Repository.upsert does not wait for it), so the next read can
/// still see the old number. The last number handed out is kept here and
/// the next one is never at or below it.
Future<Sar> _nextSar(Repository repository, String branchId, Ditto? ditto) {
  final next = _sarQueue.then((_) async {
    var sar = await rraSarAllocator(
      repository: repository,
      branchId: branchId,
      ditto: ditto,
    );
    final last = _lastSarNo[branchId];
    if (last != null && sar.sarNo <= last) {
      sar = Sar(
        id: sar.id,
        sarNo: last + 1,
        branchId: branchId,
        createdAt: sar.createdAt,
      );
      await repository.upsert<Sar>(sar);
    }
    _lastSarNo[branchId] = sar.sarNo;
    return sar;
  });
  _sarQueue = next.then<void>((_) {}, onError: (Object _) {});
  return next;
}

// --- one till at a time ------------------------------------------------------

/// This till's name on a lease: random per launch, never a device or user id.
@visibleForTesting
String rraLeaseOwner = _newLeaseOwner();

String _newLeaseOwner() {
  final random = Random.secure();
  return List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// How long a lease keeps other tills off: longer than one whole run (three
/// RRA calls).
const rraLeaseLength = Duration(minutes: 10);

/// How long a background run waits after claiming, for a claim another till
/// made at the same moment to arrive through Ditto. Both tills then read the
/// same merged winner, and only the winner sends anything.
@visibleForTesting
Duration rraLeaseSettle = const Duration(seconds: 5);

@visibleForTesting
DateTime Function() rraNow = DateTime.now;

/// Failed tries per variant since its last success, for `attempt`.
final Map<String, int> _attempts = {};

final Map<String, Timer> _resumeTimers = {};

/// Makes the 60 s resume timer. Replaceable so a test can fire it.
@visibleForTesting
Timer Function(Duration, void Function()) rraResumeTimer = Timer.new;

@visibleForTesting
void resetRraRegisterState() {
  _rraVariantLocks.clear();
  _attempts.clear();
  for (final timer in _resumeTimers.values) {
    timer.cancel();
  }
  _resumeTimers.clear();
  _sarQueue = Future<void>.value();
  _lastSarNo.clear();
  rraSarAllocator = incrementAndPersistBranchSar;
  rraResumeTimer = Timer.new;
  rraDefaultDeps = RraRegisterDeps.fromServices;
  rraLeaseSettle = const Duration(seconds: 5);
  rraNow = DateTime.now;
}

// --- RRA answers ------------------------------------------------------------

RwApiResponse _checked(String step, String itemName, RwApiResponse r) {
  if (r.resultCd == '000') return r;
  if (r.isNoReply) {
    throw RraNotAnsweringException(
      step: step,
      itemName: itemName,
      resultMsg: r.resultMsg,
    );
  }
  throw RraRegistrationException(
    step: step,
    itemName: itemName,
    resultCd: r.resultCd,
    resultMsg: r.resultMsg,
  );
}

/// One call, no retry and no wait: a silent RRA is reported at once and the
/// item is left to resume in the background.
Future<RwApiResponse> _rraOnce(
  String step,
  String itemName,
  Future<RwApiResponse> Function() call,
) async {
  final RwApiResponse r;
  try {
    r = await call();
  } on RequestOutcomeUnknownException catch (e) {
    throw RraNotAnsweringException(
      step: step,
      itemName: itemName,
      resultMsg: e.message,
      cause: e,
    );
  } on RequestNotSentException catch (e) {
    throw RraNotAnsweringException(
      step: step,
      itemName: itemName,
      resultMsg: e.message,
      cause: e,
    );
  }
  return _checked(step, itemName, r);
}

/// A write whose loss costs only a repeat later (a lease, an answer RRA
/// already gave, the final done): logged, never failing a registration. The
/// checkpoints a retry depends on (`pending`, `itemSaved`, the stock-in's
/// SAR) are written straight, and their failure stops the run.
Future<void> _bestEffort(Future<void> Function() write) async {
  try {
    await write();
  } catch (e) {
    talker.warning('rra: could not write registration state: $e');
  }
}

/// DesktopProductAdd / bulk-add RRA sequence: saveItems → SAR → saveStockItems → saveStockMaster.
///
/// With [trackRegState] (products, imports, purchases, bulk) each step is
/// recorded on the Ditto document ([RraRegState]) before and after it is
/// sent, so a registration RRA stopped answering half way is finished later
/// instead of re-created: a no-reply throws [RraNotAnsweringException] at once
/// (no retry) and, for a save, schedules one resume 60 s later.
///
/// Without it (hotel rooms) the sequence is the one from before the
/// states existed: transient errors are retried and nothing is recorded.
///
/// [trigger] is what started the run (`save`, `retry_60s`, `pay`,
/// `after_sale`, `sweep`). [itemOnly] stops after `saveItems` (Pay).
/// With [skipIfBusy] it returns false at once, sending nothing, when another
/// registration of the variant is running; otherwise it waits its turn and
/// returns true.
Future<bool> registerVariantWithRraForAdd({
  required Repository repository,
  required String branchId,
  required Variant variantToSave,
  required Variant variantInput,
  required String serverUrl,
  required Ebm ebm,
  Ditto? ditto,
  String operation = 'create',
  TaxApi? tax,
  RraRegStateStore? store,
  Future<Stock?> Function(String stockId)? getStock,
  bool trackRegState = false,
  String trigger = 'save',
  double? openingQtyOverride,
  bool itemOnly = false,
  bool skipIfBusy = false,
}) async {
  final run = _RraRegistration(
    repository: repository,
    branchId: branchId,
    variantToSave: variantToSave,
    variantInput: variantInput,
    serverUrl: serverUrl,
    ebm: ebm,
    ditto: ditto,
    operation: operation,
    tax: tax ?? _defaultTax(),
    store: store ?? DittoRraRegStateStore(ditto),
    getStock: getStock,
    trigger: trigger,
    openingQtyOverride: openingQtyOverride,
    itemOnly: itemOnly,
  );
  final ran = await withRraVariantLock<bool>(variantToSave.id, () async {
    await (trackRegState ? run.tracked() : run.untracked());
    return true;
  }, skipIfBusy: skipIfBusy);
  return ran ?? false;
}

class _RraRegistration {
  _RraRegistration({
    required this.repository,
    required this.branchId,
    required this.variantToSave,
    required this.variantInput,
    required this.serverUrl,
    required this.ebm,
    required this.ditto,
    required this.operation,
    required this.tax,
    required this.store,
    required this.getStock,
    required this.trigger,
    required this.openingQtyOverride,
    required this.itemOnly,
  });

  final Repository repository;
  final String branchId;
  final Variant variantToSave;
  final Variant variantInput;
  final String serverUrl;
  final Ebm ebm;
  final Ditto? ditto;
  final String operation;
  final TaxApi tax;
  final RraRegStateStore store;
  final Future<Stock?> Function(String stockId)? getStock;
  final String trigger;
  final double? openingQtyOverride;
  final bool itemOnly;

  var _stage = RraItemStage.saveItems;

  /// Where the opening stock-in stands ([RraStockIn]), from the document.
  String? _stockIn;

  /// Another till holds the lease: a save sends only `saveItems` and leaves
  /// the stock steps to it.
  var _leasedElsewhere = false;

  /// The branch's TIN or branch ID replaced what the variant carried.
  var _identityChanged = false;

  /// Only a user's save holds the whole variant. A background run or Pay
  /// has a copy read back from Ditto, which lacks fields `Variant.fromJson`
  /// never reads (purchase and import status among them), so it writes only
  /// what registration changed.
  bool get _fullUpsert => trigger == 'save';

  Variant get v => variantToSave;

  /// Hotel rooms: the sequence as it was before registration states.
  Future<void> untracked() async {
    // A variant whose saveItems passed but stock steps did not is a resume.
    final op = rraItemsRegisteredLocally(v) ? 'resume' : operation;
    try {
      await _untrackedSteps();
    } catch (e) {
      _reportFailure(op, e);
      rethrow;
    }
    _reportRegistered(op);
  }

  Future<void> _untrackedSteps() async {
    final stockQty = _applyStockQty();
    applyBranchEbmIdentity(v, ebm);

    if (!rraItemsRegisteredLocally(v)) {
      _checked(
        'saveItems',
        v.name,
        await retryTransientRraCall(
          () => tax.saveItem(variation: v, URI: serverUrl),
        ),
      );
      v.stockSynchronized = false;
      await _persist();
    }

    if (v.itemTyCd == '3') {
      v.ebmSynced = true;
      v.stockSynchronized = true;
      await _persist();
      return;
    }

    _stage = RraItemStage.sarNumber;
    final sar = await _nextSar(repository, branchId, ditto);

    _stage = RraItemStage.saveStockItems;
    _checked(
      'saveStockItems',
      v.name,
      await retryTransientRraCall(() => _sendStockIn(sar.sarNo, stockQty)),
    );

    _stage = RraItemStage.saveStockMaster;
    _checked(
      'saveStockMaster',
      v.name,
      await retryTransientRraCall(() => _sendMaster(stockQty)),
    );

    v.ebmSynced = true;
    v.stockSynchronized = true;
    await _persist();
  }

  /// Products, imports, purchases and bulk: every step recorded, no retries.
  /// Returns false when the registration is left to finish later.
  Future<bool> tracked() async {
    // Read inside the lock: a run that just finished shows up as done.
    final snap = await store.read(v.id);
    if (snap?.isDone ?? false) {
      v.ebmSynced = true;
      variantInput.ebmSynced = true;
      RraItemTelemetry.skipped(
        operation: operation,
        reason: 'already_registered',
        variantId: v.id,
      );
      return true;
    }
    final resume = snap?.itemSaved ?? false;
    final legacy = snap?.legacyHalfRegistered ?? false;
    final op = resume ? 'resume' : operation;
    if (snap != null) {
      v.rraRegState = snap.state ?? v.rraRegState;
      v.rraOpeningQty = snap.openingQty ?? v.rraOpeningQty;
      v.rraSarNo = snap.sarNo ?? v.rraSarNo;
      if (v.itemCd?.trim().isEmpty ?? true) v.itemCd = snap.itemCd;
      _stockIn = snap.stockIn;
    }
    if (trigger == 'save') await _claimForSave(snap);
    final bool finished;
    try {
      finished = await _trackedSteps(resume, legacy: legacy);
    } catch (e) {
      final attempt = _attempts[v.id] = (_attempts[v.id] ?? 0) + 1;
      _reportFailure(op, e, attempt: attempt, trigger: trigger);
      if (e is RraNotAnsweringException && trigger == 'save') {
        scheduleRraResume(v.id, branchId);
      }
      rethrow;
    }
    if (!finished) return false;
    final attempt = (_attempts.remove(v.id) ?? 0) + 1;
    if (trigger == 'save') {
      _reportRegistered(op);
    } else {
      RraItemTelemetry.resumed(
        trigger: trigger,
        attempt: attempt,
        variantId: v.id,
        itemCd: v.itemCd,
      );
    }
    return true;
  }

  /// Returns false when it stopped early: on purpose ([itemOnly]), or with
  /// the stock on hand not known on this till yet.
  Future<bool> _trackedSteps(bool resume, {required bool legacy}) async {
    final stockQty = _applyStockQty();
    _identityChanged = applyBranchEbmIdentity(v, ebm);

    if (!resume) {
      // Nothing has reached RRA yet, so the opening quantity is today's.
      v.rraOpeningQty = openingQtyOverride ?? stockQty;
      v.rraRegState = RraRegState.pending;
      await store.write(
        v.id,
        state: RraRegState.pending,
        openingQty: v.rraOpeningQty,
      );
    }
    // A save resends saveItems even for an item RRA has (the name or price
    // may have changed; RRA answers 000). Background runs skip it.
    if (!resume || trigger == 'save') {
      await _rraOnce(
        'saveItems',
        v.name,
        () => tax.saveItem(variation: v, URI: serverUrl),
      );
      v.stockSynchronized = false;
      // A legacy item keeps no state until it is done, so a retry still
      // sends it only its stock master, never an opening stock-in.
      if (!legacy) v.rraRegState = RraRegState.itemSaved;
      await store.write(
        v.id,
        state: legacy ? null : RraRegState.itemSaved,
        stockSynchronized: false,
      );
      await _persist();
    }

    if (v.itemTyCd == '3') {
      await _markDone();
      return true;
    }
    if (itemOnly || _leasedElsewhere) return false;

    if (legacy) {
      // Registered before states existed. Which step it stopped at is not
      // known (a stock-in RRA accepted looks the same as one never sent), a
      // product made through data-connector's Products API looks the same
      // too, and the sales history RRA's stock-outs came from may be gone
      // from this device. So RRA gets no second stock-in, only today's stock.
      if (!await _sendCurrentMaster()) return false;
      await _markDone();
      return true;
    }

    if (_stockIn != RraStockIn.accepted) {
      await _stockInOnce(v.rraOpeningQty ?? stockQty);
    }

    if (!await _sendCurrentMaster()) return false;
    await _markDone();
    return true;
  }

  /// Sends the stock master with the stock on hand when it is sent: a sale
  /// may have moved it since the run began. Returns false, sending nothing,
  /// when this till does not know that stock yet (its stock document has not
  /// arrived), so the item stays resumable instead of done without a master.
  Future<bool> _sendCurrentMaster() async {
    _stage = RraItemStage.saveStockMaster;
    final qty = await _currentStock();
    if (qty == null) {
      talker.warning(
        'rra: stock of ${v.id} not here yet, master left for later',
      );
      return false;
    }
    // approvedQty as well: without it RWTax sends nothing, and answers 000,
    // for a variant loaded without its stock.
    await _rraOnce(
      'saveStockMaster',
      v.name,
      () => tax.saveStockMaster(
        variant: v,
        URI: serverUrl,
        approvedQty: qty,
        stockMasterQty: qty,
      ),
    );
    return true;
  }

  /// A save takes the lease, so other tills' background runs keep off while
  /// it sends; when another till already holds it, the save leaves it the
  /// stock steps.
  Future<void> _claimForSave(RraRegSnapshot? snap) async {
    final now = rraNow();
    if (snap?.leasedByOther(rraLeaseOwner, now) ?? false) {
      _leasedElsewhere = true;
      return;
    }
    await _bestEffort(
      () => store.write(
        v.id,
        leaseBy: rraLeaseOwner,
        leaseUntil: now.add(rraLeaseLength),
      ),
    );
  }

  /// Sends the opening stock-in and records how it went, so it reaches RRA
  /// once. A stock-in RRA may have (sent, no answer) goes again under the
  /// same SAR, as the in-call retry did before states existed; one RRA
  /// accepted is never sent again; a refused or unsent one takes a new SAR,
  /// as RRA accepted on 2026-12-30. `rraSarNo` records the latest.
  Future<void> _stockInOnce(double openQty) async {
    final int sarNo;
    final stored = v.rraSarNo;
    if (_stockIn == RraStockIn.sending && stored != null) {
      sarNo = stored;
    } else {
      _stage = RraItemStage.sarNumber;
      sarNo = (await _nextSar(repository, branchId, ditto)).sarNo;
      v.rraSarNo = sarNo;
      await store.write(v.id, sarNo: sarNo, stockIn: RraStockIn.sending);
    }

    _stage = RraItemStage.saveStockItems;
    try {
      await _rraOnce(
        'saveStockItems',
        v.name,
        () => _sendStockIn(sarNo, openQty),
      );
    } on RraNotAnsweringException catch (e) {
      // Only a request that never left is known not to have landed.
      if (e.cause is RequestNotSentException) await _stockInFailed();
      rethrow;
    } on RraRegistrationException {
      await _stockInFailed();
      rethrow;
    } on RequestRefusedException {
      await _stockInFailed();
      rethrow;
    }
    _stockIn = RraStockIn.accepted;
    // Lost, it only means the same SAR is sent again.
    await _bestEffort(() => store.write(v.id, stockIn: RraStockIn.accepted));
  }

  Future<void> _stockInFailed() async {
    _stockIn = RraStockIn.failed;
    await _bestEffort(() => store.write(v.id, stockIn: RraStockIn.failed));
  }

  /// The stock on hand now: read fresh when it can be, else what the variant
  /// carries; 0 for a variant with no stock record. Null when its stock
  /// document is not on this till.
  Future<double?> _currentStock() async {
    final stockId = v.stockId;
    if (stockId != null && getStock != null) {
      final fresh = (await getStock!(stockId))?.currentStock;
      if (fresh != null) return fresh;
    }
    return v.stock?.currentStock ?? (stockId == null ? 0 : null);
  }

  Future<void> _markDone() async {
    v.ebmSynced = true;
    v.stockSynchronized = true;
    v.rraRegState = RraRegState.done;
    // RRA has it all; lost, this only sends the stock master again later.
    await _bestEffort(
      () => store.write(
        v.id,
        state: RraRegState.done,
        ebmSynced: true,
        stockSynchronized: true,
      ),
    );
    await _persist();
  }

  double _applyStockQty() {
    final stockQty = v.stock?.currentStock ?? 0;
    if (stockQty > 0) {
      v.qty = stockQty;
      v.rsdQty = stockQty;
    }
    return stockQty;
  }

  Future<void> _persist() async {
    _mirrorRraProgress(v, variantInput);
    if (_fullUpsert) {
      await repository.upsert<Variant>(v);
      return;
    }
    if (!_identityChanged) return;
    _identityChanged = false;
    await _bestEffort(() => store.write(v.id, tin: v.tin, bhfId: v.bhfId));
  }

  Future<RwApiResponse> _sendStockIn(int sarNo, double qty) {
    final supplyUnit = v.supplyPrice ?? 0;
    final retailUnit = v.retailPrice ?? 0;
    return tax.saveStockItems(
      updateMaster: false,
      items: [TransactionItemUtil.fromVariant(v, itemSeq: 1, approvedQty: qty)],
      tinNumber: ebm.tinNumber.toString(),
      bhFId: ebm.bhfId,
      totalSupplyPrice: supplyUnit * qty,
      totalvat: 0,
      totalAmount: retailUnit * qty,
      sarTyCd: '06',
      sarNo: sarNo.toString(),
      invoiceNumber: sarNo,
      remark: 'Stock In from adding new item',
      ocrnDt: DateTime.now().toUtc(),
      URI: serverUrl,
    );
  }

  /// Hotel rooms (untracked): as before registration states.
  Future<RwApiResponse> _sendMaster(double qty) =>
      tax.saveStockMaster(variant: v, URI: serverUrl, stockMasterQty: qty);

  void _reportFailure(String op, Object e, {int? attempt, String? trigger}) {
    RraItemTelemetry.failed(
      operation: op,
      stage: _stage,
      error: e,
      variantId: v.id,
      itemCd: v.itemCd,
      itemTyCd: v.itemTyCd,
      taxTyCd: v.taxTyCd,
      attempt: attempt,
      trigger: trigger,
    );
  }

  void _reportRegistered(String op) {
    RraItemTelemetry.registered(
      operation: op,
      variantId: v.id,
      itemCd: v.itemCd,
      itemTyCd: v.itemTyCd,
      taxTyCd: v.taxTyCd,
    );
  }
}

// --- finishing later ---------------------------------------------------------

enum RraResumeOutcome { done, notAnswering, failed, skipped }

/// Finishes [variantId]'s registration away from the save that started it.
///
/// Skips (never waits) when another registration of it is running, when the
/// variant is gone (a rolled-back hotel room) or on another branch, and when
/// it has nothing to finish: a variant with no state that is not
/// half-registered was registered before states existed and is left alone.
/// An `itemSaved` item gets only its stock steps; a `pending` one the whole
/// registration. Never throws.
Future<RraResumeOutcome> resumeRraRegistration(
  String variantId, {
  required String branchId,
  required String trigger,
  RraRegisterDeps? deps,
}) async {
  if (LocalMode.isOn) return RraResumeOutcome.skipped;
  try {
    final outcome = await withRraVariantLock<RraResumeOutcome>(
      variantId,
      () => _resume(variantId, branchId, trigger, deps ?? rraDefaultDeps()),
      skipIfBusy: true,
    );
    return outcome ?? RraResumeOutcome.skipped;
  } on RraNotAnsweringException {
    return RraResumeOutcome.notAnswering;
  } catch (e) {
    talker.warning('rra: resume ($trigger) failed: $e');
    return RraResumeOutcome.failed;
  }
}

Future<RraResumeOutcome> _resume(
  String variantId,
  String branchId,
  String trigger,
  RraRegisterDeps deps,
) async {
  final variant = await deps.getVariant(variantId);
  if (variant == null || variant.branchId != branchId) {
    return RraResumeOutcome.skipped;
  }
  final snap = await deps.store.read(variantId);
  if (snap == null || snap.isDone || !snap.resumable) {
    return RraResumeOutcome.skipped;
  }
  if (!await deps.supports(branchId)) return RraResumeOutcome.skipped;
  final ebm = await deps.loadEbm(branchId);
  final serverUrl = pickTaxServerUrl(
    ebm?.taxServerUrl,
    ebm?.remoteServerUrl,
    useRemote: vsdcIsRemote,
  );
  // The fresh row, not the cached [RraRegisterDeps.supports] answer: EBM
  // switched off stops a resume at once.
  if (ebm == null ||
      !ebm.isEbmOn ||
      serverUrl == null ||
      serverUrl.trim().isEmpty) {
    return RraResumeOutcome.skipped;
  }
  if (!await _claimForBackground(variantId, snap, deps.store)) {
    return RraResumeOutcome.skipped;
  }
  final finished = await _RraRegistration(
    repository: deps.repository,
    branchId: branchId,
    variantToSave: variant,
    variantInput: variant,
    serverUrl: serverUrl,
    ebm: ebm,
    ditto: deps.ditto,
    operation: 'resume',
    tax: deps.tax,
    store: deps.store,
    getStock: deps.getStock,
    trigger: trigger,
    openingQtyOverride: null,
    itemOnly: false,
  ).tracked();
  return finished ? RraResumeOutcome.done : RraResumeOutcome.skipped;
}

/// Every till runs the resumes and the sweep on the same Ditto documents, and
/// the per-variant lock holds only inside one till. So a background run
/// claims the variant first and goes ahead only if, after [rraLeaseSettle],
/// the claim is still its own. A lease another till holds is left alone
/// until it runs out.
Future<bool> _claimForBackground(
  String variantId,
  RraRegSnapshot snap,
  RraRegStateStore store,
) async {
  final now = rraNow();
  if (snap.leasedByOther(rraLeaseOwner, now)) return false;
  await _bestEffort(
    () => store.write(
      variantId,
      leaseBy: rraLeaseOwner,
      leaseUntil: now.add(rraLeaseLength),
    ),
  );
  if (rraLeaseSettle > Duration.zero) {
    await Future<void>.delayed(rraLeaseSettle);
  }
  final after = await store.read(variantId);
  return after != null && !after.isDone && after.leaseBy == rraLeaseOwner;
}

/// One resume of [variantId] about 60 s from now, replacing any already
/// due. Nothing in local mode, where RRA is off.
void scheduleRraResume(String variantId, String branchId) {
  if (LocalMode.isOn) return;
  _resumeTimers.remove(variantId)?.cancel();
  _resumeTimers[variantId] = rraResumeTimer(const Duration(seconds: 60), () {
    _resumeTimers.remove(variantId);
    unawaited(
      resumeRraRegistration(
        variantId,
        branchId: branchId,
        trigger: 'retry_60s',
      ),
    );
  });
}

/// Finishes half-registered items that were just sold, one at a time, after
/// the sale's own stock steps. Never throws.
Future<void> resumeRraRegistrationsAfterSale(
  Iterable<String> variantIds, {
  required String branchId,
  RraRegisterDeps? deps,
}) async {
  for (final id in variantIds.toSet()) {
    await resumeRraRegistration(
      id,
      branchId: branchId,
      trigger: 'after_sale',
      deps: deps,
    );
  }
}
