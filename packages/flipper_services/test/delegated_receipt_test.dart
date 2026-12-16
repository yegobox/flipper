import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/delegated_receipt_test.dart
//
// A desktop fulfilling a delegated copy or refund that RRA signed but that
// did not print must mark the job done, not failed: failed reads as unsigned.

void main() {
  final signed = RwApiResponse(resultCd: '000', resultMsg: 'ok');

  test('a printed receipt returns RRA\'s reply', () async {
    final result = await signDelegatedReceipt(
      () async => (
        response: signed,
        bytes: null,
        presentationReceipt: null,
        deferredPersist: null,
      ),
    );
    expect(result.response, same(signed));
    expect(result.notPrinted, isNull);
  });

  test('signed but not printed comes back signed, saying why', () async {
    final result = await signDelegatedReceipt(
      () async => throw ReceiptSignedNotPrintedException(
        receiptType: 'CS',
        cause: Exception('no printer'),
        response: signed,
      ),
    );
    expect(result.response.resultCd, '000');
    expect(result.notPrinted, contains('no printer'));
  });

  test('a receipt RRA did not sign is still an error', () {
    expect(
      signDelegatedReceipt(() async => throw Exception('RRA down')),
      throwsException,
    );
  });
}
