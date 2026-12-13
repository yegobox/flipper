import 'dart:async';
import 'dart:io';

import 'package:flipper_models/db_model_export.dart';

/// `ProxyService.strategy.saveImageLocally`, as a type so tests can fake it.
typedef SaveImageLocally =
    Future<Assets> Function({
      required File imageFile,
      required String productId,
      required String branchId,
      required String businessId,
      String? variantId,
    });

/// Saves a picked product image without touching the network.
///
/// The file is copied into the app's storage and recorded as an `Assets` row
/// with `isUploaded = false`; [scheduleSync] then asks the asset sync to
/// upload it in the background. Presigning and the transfer can take tens of
/// seconds on a weak link, so none of that may sit in front of a product
/// save (the no-customer-hangs rule).
///
/// Nothing is uploaded here, so the image cannot be uploaded twice: the only
/// uploader is `syncOfflineAssets`, which runs once at a time and flips
/// `isUploaded` when the PUT succeeds.
///
/// When [persistAssetRecord] is false the caller owns the catalog row (a new
/// variant has no id yet), so no `Assets` row may be created: a product-level
/// one would show this image on sibling variants. There is then nothing to
/// queue, so [uploadNow] runs instead, capped at [uploadBudget]; a miss
/// throws so the caller can tell the user and let them retry. This path is
/// the explicit "attach a variant image" sheet, not a sale or product save.
///
/// Returns the name the product should reference (the stored asset name).
Future<String> saveImageLocalFirst({
  required File file,
  required String productId,
  required String branchId,
  required String businessId,
  required String fallbackName,
  required SaveImageLocally saveLocally,
  required Future<void> Function() scheduleSync,
  String? variantId,
  bool persistAssetRecord = true,
  Future<void> Function()? uploadNow,
  Duration uploadBudget = const Duration(seconds: 15),
}) async {
  if (!persistAssetRecord) {
    await uploadNow!().timeout(uploadBudget);
    return fallbackName;
  }
  final asset = await saveLocally(
    imageFile: file,
    productId: productId,
    branchId: branchId,
    businessId: businessId,
    variantId: variantId,
  );
  // Fire and forget: a failed kick is picked up by the sync's own timer and
  // connectivity triggers, so it must never fail the save.
  unawaited(scheduleSync().catchError((Object _) {}));
  return asset.assetName ?? fallbackName;
}
