import 'dart:convert';

import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_web/features/custom_payment/data/custom_payment_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Records each POST body and answers with a started MoMo payment.
class _RecordingHttp implements PaymentsHttpClient {
  final List<Map<String, dynamic>> bodies = [];

  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) async =>
      http.Response('{}', 500);

  @override
  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) async {
    bodies.add(jsonDecode(body as String) as Map<String, dynamic>);
    return http.Response(
      jsonEncode({
        'id': 'cp-1',
        'business_id': 'biz-1',
        'plan_id': 'plan-1',
        'rail': 'momo',
        'amount': 25000,
        'currency': 'RWF',
        'rule': 'monthly',
        'status': 'awaiting_approval',
        'next_action': 'approve_on_phone',
      }),
      200,
    );
  }
}

CustomPaymentDraft _draft({int? pricePerMonth}) => CustomPaymentDraft(
  businessId: 'biz-1',
  amountRwf: 25000,
  cadence: CustomPaymentCadence.monthly,
  rail: CustomPaymentRail.momo,
  phoneNumber: '0788123456',
  pricePerMonth: pricePerMonth,
);

void main() {
  setUp(() => setPaymentsApiBaseUrlOverride('https://connector.test'));
  tearDown(() {
    setPaymentsApiBaseUrlOverride(null);
    resetPaymentsApiBaseUrlCache();
  });

  group('FlipperPaymentsCustomPaymentApi.create', () {
    test('passes a positive price per month as price_per_month', () async {
      final http = _RecordingHttp();
      final api = FlipperPaymentsCustomPaymentApi(staffToken: 't', http: http);

      await api.create(_draft(pricePerMonth: 20000));

      expect(http.bodies.single['price_per_month'], 20000);
      expect(http.bodies.single['amount'], 25000);
    });

    test('leaves price_per_month out when not set or not positive', () async {
      final http = _RecordingHttp();
      final api = FlipperPaymentsCustomPaymentApi(staffToken: 't', http: http);

      await api.create(_draft());
      await api.create(_draft(pricePerMonth: 0));

      expect(http.bodies, hasLength(2));
      for (final body in http.bodies) {
        expect(body.containsKey('price_per_month'), isFalse);
      }
    });
  });
}
