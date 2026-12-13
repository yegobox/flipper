import 'dart:async';
import 'dart:io';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/local_first_image.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final file = File('/tmp/pic.jpg');

  test('saves locally, kicks the sync, and returns the stored name', () async {
    var kicks = 0;
    Map<String, Object?>? seen;
    final name = await saveImageLocalFirst(
      file: file,
      productId: 'p1',
      branchId: 'b1',
      businessId: 'biz',
      variantId: 'v1',
      fallbackName: 'fallback.jpg',
      saveLocally:
          ({
            required imageFile,
            required productId,
            required branchId,
            required businessId,
            variantId,
          }) async {
            seen = {
              'file': imageFile,
              'product': productId,
              'branch': branchId,
              'business': businessId,
              'variant': variantId,
            };
            return Assets(assetName: '123_pic.jpg', isUploaded: false);
          },
      scheduleSync: () async => kicks++,
    );
    expect(name, '123_pic.jpg');
    expect(kicks, 1);
    expect(seen, {
      'file': file,
      'product': 'p1',
      'branch': 'b1',
      'business': 'biz',
      'variant': 'v1',
    });
  });

  test('falls back to the picked name when the asset has none', () async {
    final name = await saveImageLocalFirst(
      file: file,
      productId: 'p1',
      branchId: 'b1',
      businessId: 'biz',
      fallbackName: 'fallback.jpg',
      saveLocally:
          ({
            required imageFile,
            required productId,
            required branchId,
            required businessId,
            variantId,
          }) async => Assets(isUploaded: false),
      scheduleSync: () async {},
    );
    expect(name, 'fallback.jpg');
  });

  test(
    'never waits on the sync: a hanging or failing kick is harmless',
    () async {
      Future<Assets> save({
        required File imageFile,
        required String productId,
        required String branchId,
        required String businessId,
        String? variantId,
      }) async => Assets(assetName: 'a.jpg', isUploaded: false);

      // A sync that never finishes must not delay the save.
      final hang = Completer<void>();
      expect(
        await saveImageLocalFirst(
          file: file,
          productId: 'p',
          branchId: 'b',
          businessId: 'x',
          fallbackName: 'f',
          saveLocally: save,
          scheduleSync: () => hang.future,
        ),
        'a.jpg',
      );
      // A sync that throws must not fail it either.
      expect(
        await saveImageLocalFirst(
          file: file,
          productId: 'p',
          branchId: 'b',
          businessId: 'x',
          fallbackName: 'f',
          saveLocally: save,
          scheduleSync: () async => throw StateError('offline'),
        ),
        'a.jpg',
      );
      await Future<void>.delayed(Duration.zero);
    },
  );

  test('without a catalog row it uploads now, within a budget', () async {
    var saved = 0;
    var uploaded = 0;
    Future<Assets> save({
      required File imageFile,
      required String productId,
      required String branchId,
      required String businessId,
      String? variantId,
    }) async {
      saved++;
      return Assets(assetName: 'a.jpg', isUploaded: false);
    }

    final name = await saveImageLocalFirst(
      file: file,
      productId: 'p',
      branchId: 'b',
      businessId: 'x',
      fallbackName: 'picked.jpg',
      saveLocally: save,
      scheduleSync: () async {},
      persistAssetRecord: false,
      uploadNow: () async => uploaded++,
    );
    expect(name, 'picked.jpg');
    expect(saved, 0, reason: 'no product-level Assets row for a new variant');
    expect(uploaded, 1);

    // A link that never answers fails the attach instead of hanging it.
    await expectLater(
      saveImageLocalFirst(
        file: file,
        productId: 'p',
        branchId: 'b',
        businessId: 'x',
        fallbackName: 'picked.jpg',
        saveLocally: save,
        scheduleSync: () async {},
        persistAssetRecord: false,
        uploadNow: () => Completer<void>().future,
        uploadBudget: const Duration(milliseconds: 50),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });
}
