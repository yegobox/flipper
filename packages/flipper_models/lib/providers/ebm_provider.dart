import 'package:flipper_services/log_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart' show FutureProvider;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:supabase_models/brick/models/ebm.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

part 'ebm_provider.g.dart';

/// Thrown by [_loadBranchEbm] when no branch is chosen yet.
class _NoBranch implements Exception {
  const _NoBranch();
}

/// Box key holding the branch the cached `vatEnabled` flag was read for.
const vatEnabledBranchIdKey = 'vatEnabledBranchId';

/// The cached `vatEnabled` flag, as a stand-in for [branchId] when its EBM row
/// cannot be read. The flag is one global key and a branch switch does not
/// reset it, so it is trusted only when it was read for [branchId]; any other
/// branch, or no record of one, is the old default: no VAT.
bool cachedVatEnabledFor(String? branchId) {
  final box = ProxyService.box;
  return branchId != null &&
      box.readString(key: vatEnabledBranchIdKey) == branchId &&
      box.vatEnabled();
}

/// The only way to write the cached `vatEnabled` flag: it always goes with
/// the branch it was read for, or [cachedVatEnabledFor] would hand one
/// branch's flag to another after a branch switch.
extension VatEnabledCache on LocalStorage {
  /// Caches [value] as [branchId]'s `vatEnabled` flag. Pass `''` when the
  /// branch is unknown: no branch matches it, so the flag reads as no VAT.
  /// Both writes land in the box cache synchronously, so no reader sees the
  /// flag paired with the wrong branch.
  Future<void> cacheVatEnabled({
    required String branchId,
    required bool value,
  }) async {
    await Future.wait([
      writeBool(key: 'vatEnabled', value: value),
      writeString(key: vatEnabledBranchIdKey, value: branchId),
    ]);
  }
}

/// The current branch's EBM row, fetched remotely when possible so a device
/// sees an EBM support enabled on the server. Also keeps the `vatEnabled`
/// box key (read synchronously by the tax-code pickers) in step.
///
/// Throws [_NoBranch] before a branch is chosen; `null` means "no EBM row".
Future<Ebm?> _loadBranchEbm() async {
  final branchId = ProxyService.box.getBranchId();
  if (branchId == null) throw const _NoBranch();

  final ebm = await ProxyService.strategy.ebm(
    branchId: branchId,
    fetchRemote: true,
  );
  // No row (offline, a failed lookup) must not read as "VAT off": that flips
  // the POS catalog to tax code D and a VAT shop prints D receipts. Keep the
  // cached flag until a real row says otherwise.
  if (ebm != null) {
    await ProxyService.box.cacheVatEnabled(
      branchId: branchId,
      value: ebm.vatEnabled == true,
    );
  }
  if (ProxyService.box.getUserLoggingEnabled() ?? false) {
    await LogService().logException(
      "Logger ${ebm?.vatEnabled}",
      type: 'business_fetch',
      tags: {
        'userId': ProxyService.box.getUserId()?.toString() ?? 'unknown',
        'method': 'businessesProvider',
      },
    );
  }
  return ebm;
}

/// Whether the branch is VAT-registered. Picks tax codes (A/B/C vs D) and VAT
/// display. This is **not** "EBM on": a branch can fiscalise through EBM
/// without VAT registration. Use [ebmOnProvider] for that.
@riverpod
Future<bool> ebmVatEnabled(Ref ref) async {
  ref.keepAlive();
  try {
    return (await _loadBranchEbm())?.vatEnabled ?? false;
  } catch (e) {
    // No branch, or the read failed: default to no VAT.
    return false;
  }
}

/// Whether the branch fiscalises through RRA EBM (`Ebm.isEbmOn`), without
/// the `false` fallback of [ebmOnProvider]: throws when there is no branch or
/// the EBM row cannot be read. For paths where a wrong "off" would skip RRA,
/// such as refunds.
Future<bool> loadEbmOn() async => (await _loadBranchEbm())?.isEbmOn ?? false;

/// Whether the branch fiscalises through RRA EBM (`Ebm.isEbmOn`): the same
/// switch Pay, refunds and stock movements read through `isTaxEnabled`.
/// An unreadable status reads as off; use [loadEbmOn] where that is unsafe.
///
/// It reads the box's branch, so a branch switch or user switch must
/// invalidate it.
final ebmOnProvider = FutureProvider<bool>((ref) async {
  try {
    return await loadEbmOn();
  } catch (e) {
    return false;
  }
});

/// Synchronous helper to get VAT enabled status from EBM configuration
/// This is used in non-widget contexts where providers can't be used
/// Returns a Future that resolves to the VAT enabled status
Future<bool> getVatEnabledFromEbm() async =>
    (await tryVatEnabledFromEbm()) ??
    cachedVatEnabledFor(ProxyService.box.getBranchId());

/// [getVatEnabledFromEbm], but `null` when the EBM could not be read, so a
/// caller can keep its old behaviour instead of assuming "no VAT".
Future<bool?> tryVatEnabledFromEbm() async {
  try {
    // No row keeps this branch's cached flag (see [cachedVatEnabledFor]).
    final ebm = await _loadBranchEbm();
    return ebm == null
        ? cachedVatEnabledFor(ProxyService.box.getBranchId())
        : ebm.vatEnabled == true;
  } catch (e) {
    return null;
  }
}
