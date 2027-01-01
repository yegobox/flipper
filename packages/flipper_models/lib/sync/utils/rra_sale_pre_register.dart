import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_services/constants.dart'
    show pickTaxServerUrl, vsdcIsRemote;
import 'package:flipper_web/core/local_mode/local_mode.dart';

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
/// A real refusal is thrown as the [RraRegistrationException] it is.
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
  if (willSign != null && !await willSign()) return;

  final d = deps ?? rraRegisterDeps();
  final branchId = pending.values.first.branchId;
  final ebm = await d.loadEbm(branchId);
  final serverUrl = pickTaxServerUrl(
    ebm?.taxServerUrl,
    ebm?.remoteServerUrl,
    useRemote: vsdcIsRemote,
  );
  if (ebm == null || serverUrl == null || serverUrl.trim().isEmpty) return;

  try {
    for (final v in pending.values) {
      await registerVariantWithRraForAdd(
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
      );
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
