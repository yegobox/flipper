import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_services/constants.dart'
    show pickTaxServerUrl, vsdcIsRemote;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// How long Pay waits for RRA to take an item: the sale's own signing limit.
/// saveItems on its own may wait 120 s for an answer.
@visibleForTesting
Duration rraPayRegisterBudget = const Duration(seconds: 20);

/// Items RRA refused at Pay in this launch: not sent again at every sale.
final Set<String> _refusedAtPay = {};

@visibleForTesting
void resetPayPreRegister() {
  _refusedAtPay.clear();
  rraPayRegisterBudget = const Duration(seconds: 20);
}

const _notAnsweringInTime = 'RRA did not answer in time. Try again.';

/// POS Pay, before the sale goes to RRA: registers (`saveItems` only) every
/// cart variant whose registration never got past `pending`, so the sale
/// names items RRA knows. The stock steps are left to the after-sale resume.
///
/// [variants] are the copies Pay already loaded; a cart with no pending item
/// returns before any await, so a normal sale makes no extra call.
/// [preSaleLevels] (stock id → quantity at Pay) is the opening quantity.
///
/// When RRA does not answer, this throws what a silent `saveSales` throws
/// (the request's own error, else [RequestOutcomeUnknownException]), so Pay
/// fails as in any RRA outage: the cart stays open and nothing is deducted.
/// The same when the whole of it, [willSign] and the EBM lookup included,
/// takes longer than [rraPayRegisterBudget], or when a background run is
/// registering the item right now: Pay never queues behind it.
///
/// A real refusal does not stop the sale: it goes to `saveSales` as it did
/// before items were registered at Pay, the refusal is reported (as
/// `rra_item_failed`, trigger `pay`) and the item is not sent again at Pay
/// until the app restarts.
Future<void> preRegisterPendingSaleVariants({
  required Iterable<Variant> variants,
  Map<String, double> preSaleLevels = const {},
  Future<bool> Function()? willSign,
  RraRegisterDeps? deps,
}) async {
  final pending = <String, Variant>{};
  for (final v in variants) {
    if (v.rraRegState == RraRegState.pending)
      pending.putIfAbsent(v.id, () => v);
  }
  if (pending.isEmpty) return;
  if (LocalMode.isOn) return;

  // One limit for the lot, started before the first await.
  final elapsed = Stopwatch()..start();
  Future<R> inBudget<R>(Future<R> work) {
    final left = rraPayRegisterBudget - elapsed.elapsed;
    return work.timeout(
      left.isNegative ? Duration.zero : left,
      onTimeout: () =>
          throw RequestOutcomeUnknownException(_notAnsweringInTime),
    );
  }

  if (willSign != null && !await inBudget(willSign())) return;

  final d = deps ?? rraRegisterDeps();
  final branchId = pending.values.first.branchId;
  final ebm = await inBudget(d.loadEbm(branchId));
  final serverUrl = pickTaxServerUrl(
    ebm?.taxServerUrl,
    ebm?.remoteServerUrl,
    useRemote: vsdcIsRemote,
  );
  if (ebm == null || serverUrl == null || serverUrl.trim().isEmpty) return;

  try {
    for (final v in pending.values) {
      if (_refusedAtPay.contains(v.id)) continue;
      try {
        await _register(
          v,
          branchId,
          serverUrl,
          ebm,
          d,
          preSaleLevels,
          inBudget,
        );
      } on RraNotAnsweringException {
        rethrow;
      } on RraRegistrationException {
        _refusedAtPay.add(v.id);
      } on RequestRefusedException {
        _refusedAtPay.add(v.id);
      }
    }
  } on RraNotAnsweringException catch (e, s) {
    final cause = e.cause;
    if (cause is RequestNotSentException ||
        cause is RequestOutcomeUnknownException) {
      Error.throwWithStackTrace(cause!, s);
    }
    Error.throwWithStackTrace(RequestOutcomeUnknownException(e.resultMsg), s);
  }
}

Future<void> _register(
  Variant v,
  String branchId,
  String serverUrl,
  Ebm ebm,
  RraRegisterDeps d,
  Map<String, double> preSaleLevels,
  Future<bool> Function(Future<bool>) inBudget,
) async {
  final ran = await inBudget(
    registerVariantWithRraForAdd(
      repository: d.repository,
      branchId: branchId,
      variantToSave: v,
      variantInput: v,
      serverUrl: serverUrl,
      ebm: ebm,
      ditto: d.ditto,
      tax: d.tax,
      store: d.store,
      getStock: d.getStock,
      trackRegState: true,
      trigger: 'pay',
      itemOnly: true,
      openingQtyOverride: preSaleLevels[v.stockId] ?? v.stock?.currentStock,
      skipIfBusy: true,
    ),
  );
  if (!ran) throw RequestOutcomeUnknownException(_notAnsweringInTime);
}
