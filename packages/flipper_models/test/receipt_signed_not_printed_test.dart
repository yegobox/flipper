import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/receipt_signed_not_printed_test.dart

void main() {
  test('copies and refunds are signed before they print', () {
    for (final t in ['CS', 'CR', 'NR', 'TR', ' cs ']) {
      expect(printFailureFollowsSigning(t), isTrue, reason: t);
    }
  });

  test('a sale, training or proforma print failure stays an error', () {
    for (final t in ['NS', 'TS', 'PS', 'CP', '']) {
      expect(printFailureFollowsSigning(t), isFalse, reason: t);
    }
  });

  test('the exception says what was signed and why it did not print', () {
    final e = ReceiptSignedNotPrintedException(
      receiptType: 'CS',
      cause: Exception('PathNotFoundException'),
      response: RwApiResponse(resultCd: '000', resultMsg: 'ok'),
    );
    expect(e.toString(), contains('CS'));
    expect(e.toString(), contains('PathNotFoundException'));
  });
}
