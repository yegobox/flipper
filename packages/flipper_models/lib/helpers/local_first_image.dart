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
}) async {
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
