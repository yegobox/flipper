import 'dart:convert';

import 'package:flipper_models/order_form_whatsapp_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  OrderFormWhatsAppClient client(String branch, Map<String, dynamic> reply) =>
      OrderFormWhatsAppClient(
        baseUrl: 'https://connector.example/',
        branchId: branch,
        logHttp: false,
        httpClient: MockClient((request) async {
          expect(request.headers['X-Flipper-Branch'], branch);
          return http.Response(jsonEncode(reply), 200);
        }),
      );

  test('an unknown branch counts as the shared, credit-charged number', () {
    expect(WhatsAppSenderCache.ownNumber('never-seen'), isFalse);
  });

  test('send results teach the cache which number the branch uses', () async {
    final own = client('b-own', {'ok': true, 'sender': 'branch'});
    final result = await own.sendText(phone: '250700000001', text: 'hi');
    expect(result.sender, 'branch');
    expect(WhatsAppSenderCache.ownNumber('b-own'), isTrue);

    // Disconnected later: the shared number is used, so credits apply again.
    await client('b-own', {
      'ok': true,
      'sender': 'shared',
    }).sendText(phone: '250700000001', text: 'hi');
    expect(WhatsAppSenderCache.ownNumber('b-own'), isFalse);
  });

  test('an older connector without sender leaves the cache alone', () async {
    WhatsAppSenderCache.remember('b-old', true);
    await client('b-old', {'ok': true}).sendText(phone: '1', text: 'hi');
    expect(WhatsAppSenderCache.ownNumber('b-old'), isTrue);
  });
}
