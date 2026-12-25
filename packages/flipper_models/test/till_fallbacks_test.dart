import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/till_fallbacks_test.dart
//
// A computer signing another till's receipt used its own customer, tender and
// refund reason wherever the sale left them open.

class _Box extends Mock implements LocalStorage {}

void main() {
  setUp(() async {
    await getIt.reset();
    final box = _Box();
    when(() => box.customerName()).thenReturn('Mine');
    when(() => box.currentSaleCustomerPhoneNumber()).thenReturn('0780');
    when(() => box.customerTin()).thenReturn('111');
    when(() => box.purchaseCode()).thenReturn('PC1');
    when(() => box.getRefundReason()).thenReturn('05');
    when(() => box.pmtTyCd()).thenReturn('01');
    getIt.registerSingleton<LocalStorage>(box);
  });
  tearDown(getIt.reset);

  Map<String, String?> read(TillFallbacks t) => {
    'customerName': t.customerName,
    'customerPhone': t.customerPhone,
    'customerTin': t.customerTin,
    'purchaseCode': t.purchaseCode,
    'refundReason': t.refundReason,
    'paymentTypeCode': t.paymentTypeCode,
  };

  test("normally they are this till's own", () {
    expect(TillFallbacks.isForAnotherTill, isFalse);
    expect(read(TillFallbacks.current), {
      'customerName': 'Mine',
      'customerPhone': '0780',
      'customerTin': '111',
      'purchaseCode': 'PC1',
      'refundReason': '05',
      'paymentTypeCode': '01',
    });
  });

  test(
    "for another till's receipt they are that till's, even if unknown",
    () async {
      const sender = TillFallbacks(customerName: 'Theirs', refundReason: '06');
      final during = await TillFallbacks.runForJob(sender, () async {
        await Future<void>.delayed(Duration.zero);
        expect(TillFallbacks.isForAnotherTill, isTrue);
        return read(TillFallbacks.current);
      });
      expect(during, sender.toJson());
      expect(during['customerTin'], isNull);
      expect(TillFallbacks.current.customerName, 'Mine');
      expect(TillFallbacks.fromJson(sender.toJson()).toJson(), sender.toJson());
    },
  );
}
