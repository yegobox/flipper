import 'dart:io';

import 'package:flipper_models/services/r2_storage_service.dart';
import 'package:flipper_services/receipt_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ReceiptSyncService.isUploadNetworkError (receipt stays queued)', () {
    test('R2 network failures, sockets and DNS are retryable', () {
      expect(
        ReceiptSyncService.isUploadNetworkError(R2NetworkException('offline')),
        isTrue,
      );
      expect(
        ReceiptSyncService.isUploadNetworkError(const SocketException('x')),
        isTrue,
      );
      expect(
        ReceiptSyncService.isUploadNetworkError(
          Exception('Failed host lookup: connector'),
        ),
        isTrue,
      );
    });

    test('a definite refusal is not treated as offline', () {
      expect(
        ReceiptSyncService.isUploadNetworkError(
          R2RejectedException(404, 'branch not found'),
        ),
        isFalse,
      );
    });
  });
}
