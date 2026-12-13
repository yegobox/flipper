import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flipper_models/helperModels/random.dart';
import 'package:flipper_models/helpers/local_first_image.dart';
import 'package:flipper_models/services/r2_storage_service.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/abstractions/upload.dart';
import 'package:flipper_services/asset_sync_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/locator.dart' as loc;
import 'package:flipper_services/app_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:talker_flutter/talker_flutter.dart';

class UploadViewModel extends ProductViewModel {
  final appService = loc.getIt<AppService>();
  File? selectedImage;
  WidgetRef? ref;
  final ImagePicker _imagePicker = ImagePicker();

  void setRef(WidgetRef ref) {
    this.ref = ref;
  }

  Future<Product> browsePictureFromGallery({
    required String id,
    required URLTYPE urlType,
  }) async {
    return await uploadImage(id: id, urlType: urlType);
  }

  Future<Product> takePicture({
    required String productId,
    required URLTYPE urlType,
  }) async {
    return await uploadImage(
      id: productId,
      urlType: urlType,
      source: ImageSource.camera,
    );
  }

  Future<Product> uploadImage({
    required String id,
    required URLTYPE urlType,
    ImageSource? source,
  }) async {
    await uploadAssetName(
      id: id,
      urlType: urlType,
      source: source,
      updateProductImage: true,
      persistAssetRecord: true,
    );
    final branchId = ProxyService.box.getBranchId()!;
    return (await ProxyService.strategy.getProduct(
      id: id,
      branchId: branchId,
      businessId: ProxyService.box.getBusinessId()!,
    ))!;
  }

  /// Uploads an image and returns the asset filename.
  ///
  /// Local first: the image is saved on the device as an `Assets` row linked
  /// to [id] (isUploaded=false) and the asset sync uploads it to R2 in the
  /// background, so this never waits on the network. With
  /// [persistAssetRecord] false (a new variant, whose row the caller owns) no
  /// row is written, so the image is uploaded right away instead, capped at
  /// 15 s. When [updateProductImage] is false the product's `imageUrl` is left
  /// alone.
  Future<String> uploadAssetName({
    required String id,
    required URLTYPE urlType,
    ImageSource? source,
    bool updateProductImage = true,
    bool persistAssetRecord = true,
    String? variantId,
  }) async {
    final talker = TalkerFlutter.init();

    String branchId = ProxyService.box.getBranchId()!;
    final uuid = randomNumber().toString();

    String pickedPath = '';
    String pickedExtension = '';

    // On mobile we can allow camera/gallery via ImagePicker, while desktop keeps FilePicker.
    if (!kIsWeb && source != null && (Platform.isAndroid || Platform.isIOS)) {
      final XFile? image = await _imagePicker.pickImage(source: source);
      if (image == null) {
        debugPrint('No image selected');
        throw Exception('No file selected');
      }
      pickedPath = image.path;
      pickedExtension = p
          .extension(image.path)
          .replaceFirst('.', '')
          .toLowerCase()
          .trim();
    } else {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        withData: false,
        withReadStream: false,
        allowedExtensions: ['jpg', 'png', 'jpeg'],
      );

      if (result == null) {
        debugPrint('No file selected');
        throw Exception('No file selected');
      }
      final platformFile = result.files.single;
      pickedPath = platformFile.path ?? '';
      final ext = (platformFile.extension ?? p.extension(platformFile.name))
          .replaceFirst('.', '')
          .toLowerCase()
          .trim();
      pickedExtension = ext;
    }

    if (pickedPath.isEmpty) {
      debugPrint('No file selected');
      throw Exception('No file selected');
    }
    final effectiveExt = pickedExtension.isEmpty ? 'jpg' : pickedExtension;
    final uniqueFileName = '$uuid.$effectiveExt';

    try {
      // Local first: nothing here waits on the network. The image is saved
      // as isUploaded=false and the asset sync uploads it in the background.
      final storedName = await saveImageLocalFirst(
        file: File(pickedPath),
        productId: id,
        branchId: branchId,
        businessId: ProxyService.box.getBusinessId()!,
        variantId: variantId,
        fallbackName: uniqueFileName,
        saveLocally: ProxyService.strategy.saveImageLocally,
        scheduleSync: AssetSyncService().syncNow,
        persistAssetRecord: persistAssetRecord,
        uploadNow: () async {
          await savePickedFilePathLocally(pickedPath, uniqueFileName);
          await R2StorageService().uploadFile(
            kind: 'branch',
            branchId: branchId,
            name: uniqueFileName,
            file: File(pickedPath),
          );
        },
      );

      if (updateProductImage) {
        await ProxyService.strategy.updateProduct(
          productId: id,
          imageUrl: storedName,
          branchId: ProxyService.box.getBranchId()!,
          businessId: ProxyService.box.getBusinessId()!,
        );
      }

      talker.warning('File uploaded and database updated successfully.');
      return storedName;
    } catch (e, s) {
      talker.warning('General Exception: $e');
      talker.error(s);
      rethrow;
    }
  }

  /// Upload an already-picked local image path and return the generated filename.
  ///
  /// Use this when the UI needs to show an immediate preview from [pickedPath]
  /// while the upload runs.
  Future<String> uploadPickedImagePath({
    required String pickedPath,
    required String id,
    required URLTYPE urlType,
    bool updateProductImage = true,
    bool persistAssetRecord = true,
    String? variantId,
  }) async {
    final talker = TalkerFlutter.init();
    final branchId = ProxyService.box.getBranchId()!;
    final uuid = randomNumber().toString();

    final pickedExtension = p
        .extension(pickedPath)
        .replaceFirst('.', '')
        .toLowerCase()
        .trim();
    final effectiveExt = pickedExtension.isEmpty ? 'jpg' : pickedExtension;
    final uniqueFileName = '$uuid.$effectiveExt';

    try {
      // Local first: nothing here waits on the network. The image is saved
      // as isUploaded=false and the asset sync uploads it in the background.
      final storedName = await saveImageLocalFirst(
        file: File(pickedPath),
        productId: id,
        branchId: branchId,
        businessId: ProxyService.box.getBusinessId()!,
        variantId: variantId,
        fallbackName: uniqueFileName,
        saveLocally: ProxyService.strategy.saveImageLocally,
        scheduleSync: AssetSyncService().syncNow,
        persistAssetRecord: persistAssetRecord,
        uploadNow: () async {
          await savePickedFilePathLocally(pickedPath, uniqueFileName);
          await R2StorageService().uploadFile(
            kind: 'branch',
            branchId: branchId,
            name: uniqueFileName,
            file: File(pickedPath),
          );
        },
      );

      if (updateProductImage) {
        await ProxyService.strategy.updateProduct(
          productId: id,
          imageUrl: storedName,
          branchId: ProxyService.box.getBranchId()!,
          businessId: ProxyService.box.getBusinessId()!,
        );
      }

      return storedName;
    } catch (e, s) {
      talker.warning('General Exception: $e');
      talker.error(s);
      rethrow;
    }
  }

  Future<void> savePickedFileLocally(
    PlatformFile platformFile,
    String fileName,
  ) async {
    final appSupportDir = await getApplicationSupportDirectory();
    final localFile = File('${appSupportDir.path}/$fileName');

    if (platformFile.path != null) {
      await File(platformFile.path!).copy(localFile.path);
    } else if (platformFile.bytes != null) {
      await localFile.writeAsBytes(platformFile.bytes!);
    } else if (platformFile.readStream != null) {
      final sink = localFile.openWrite();
      await platformFile.readStream!.pipe(sink);
      await sink.close();
    }
  }

  Future<void> savePickedFilePathLocally(String path, String fileName) async {
    final appSupportDir = await getApplicationSupportDirectory();
    final localFile = File('${appSupportDir.path}/$fileName');
    await File(path).copy(localFile.path);
  }

  FutureOr<void> saveAsset({
    required String productId,
    required assetName,
    String? variantId,
  }) async {
    await ProxyService.strategy.addAsset(
      productId: productId,
      assetName: assetName,
      branchId: ProxyService.box.getBranchId()!,
      businessId: ProxyService.box.getBusinessId()!,
      variantId: variantId,
    );
  }
}
