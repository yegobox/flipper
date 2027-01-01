import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/proxy.dart';

/// Whether EBM/RRA will actually sign a receipt for the current branch.
///
/// Mirrors the gate `finalizePayment` applies before calling
/// `handleReceiptGeneration`: VAT must be enabled on the branch EBM record, a
/// tax server must be configured, the device must have a `bhfId`, and the tax
/// service must not be stopped.
///
/// Callers use this to avoid asking for EBM-only input (a purchase code) from a
/// business whose sale will never reach RRA. On any failure this returns
/// `false` — the sale still completes, it just is not blocked on that input.
///
/// [fetchRemote] false reads only the cached EBM row, as `finalizePayment`
/// does, so the answer never waits on Supabase.
Future<bool> ebmWillSignReceipt({bool fetchRemote = true}) async {
  try {
    final businessId = ProxyService.box.getBusinessId();
    final branchId = _branchId();
    if (businessId == null || branchId == null) return false;
    if (ProxyService.box.stopTaxService() ?? false) return false;
    if ((await ProxyService.box.bhfId()) == null) return false;

    final capella = _capella();
    final taxEnabled = await capella.isTaxEnabled(
      businessId: businessId,
      branchId: branchId,
    );
    if (!taxEnabled) return false;

    final ebm = await capella.ebm(branchId: branchId, fetchRemote: fetchRemote);
    return ebm?.taxServerUrl != null;
  } catch (e, s) {
    talker.error('Failed to resolve EBM receipt-signing state', e, s);
    return false;
  }
}

/// Whether a sale to a customer with a TIN must carry the buyer's RRA purchase
/// code on the current branch.
///
/// Supabase `ebms.purchase_code_required` (server-owned, set in the
/// dashboard). When it is false Flipper never asks for the code: not on a sale,
/// an exchange, a refund or a copy. `RWTax` then sends the TIN only in
/// `receipt.custTin`. Anything unknown (no branch, no EBM row, a failed or
/// slow lookup) keeps asking, as before.
///
/// Reads the cached row (`fetchRemote: false`): Pay and the exchange call
/// [ebmWillSignReceipt] first, which just refreshed it from Supabase. The
/// timeout keeps a cache miss on a dead network from holding the till.
Future<bool> branchRequiresPurchaseCode() async {
  try {
    final branchId = _branchId();
    if (branchId == null) return true;
    final ebm = await _capella()
        .ebm(branchId: branchId, fetchRemote: false)
        .timeout(purchaseCodeLookupTimeout);
    return ebm?.requiresPurchaseCode ?? true;
  } catch (e, s) {
    talker.error('Failed to resolve purchase-code requirement', e, s);
    return true;
  }
}

/// How long [branchRequiresPurchaseCode] waits before falling back to asking.
const purchaseCodeLookupTimeout = Duration(seconds: 3);

String? _branchId() => ProxyService.box.getBranchId();

DatabaseSyncInterface _capella() => ProxyService.getStrategy(Strategy.capella);
