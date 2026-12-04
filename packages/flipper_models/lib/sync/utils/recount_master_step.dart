import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';

/// The stock-master call of a recount, run once RRA has already accepted the
/// stock I/O (`saveStockItems`) for the same count.
///
/// Never throws and never repeats [call]: a throw here would make the recount
/// retryable, and a retry posts the adjustment a second time under a new SAR.
/// A refusal or a failure is logged; the stock keeps `ebmSynced: false` from
/// the recount, so it stays marked for an RRA resync. Returns whether RRA
/// accepted the master.
Future<bool> recountMasterStep(
  Future<RwApiResponse> Function() call, {
  String? variantName,
}) async {
  try {
    final resp = await call();
    if (resp.resultCd == '000') return true;
    talker.error(
      'Recount stock master refused after stock I/O was accepted '
      '(${resp.resultCd}) for $variantName; left pending for resync.',
    );
  } catch (e, s) {
    talker.error(
      'Recount stock master failed after stock I/O was accepted for '
      '$variantName; left pending for resync.',
      e,
      s,
    );
  }
  return false;
}
