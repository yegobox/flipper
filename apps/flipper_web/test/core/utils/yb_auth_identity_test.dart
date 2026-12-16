// YBAuthIdentity.generateJWT, the apihub call behind every Ditto cloud login.
// Each reply is driven on purpose through a mock client; DittoSingleton's own
// auth tests (ditto_singleton_store_test.dart) need a real store.
import 'dart:async';
import 'dart:convert';

import 'package:flipper_web/core/secrets.dart';
import 'package:flipper_web/core/utils/ditto_singleton.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _appId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

Future<String> _jwt(MockClientHandler reply) => http.runWithClient(
  () => YBAuthIdentity.generateJWT('u1@flipper.rw', true, appId: _appId),
  () => MockClient(reply),
);

void main() {
  test('asks apihub for the user and app, and returns its token', () async {
    late http.Request sent;
    final token = await _jwt((request) async {
      sent = request;
      return http.Response(jsonEncode({'token': 'jwt-1'}), 200);
    });

    expect(token, 'jwt-1');
    expect(sent.method, 'POST');
    expect(
      sent.url,
      Uri.parse('${AppSecrets.apihubProdDomain}/v2/api/auth/ditto/login'),
    );
    expect(sent.headers['Content-Type'], startsWith('application/json'));
    expect(jsonDecode(sent.body), {'userId': 'u1@flipper.rw', 'appId': _appId});
  });

  test('a refusal throws with its status and body', () async {
    await expectLater(
      _jwt((_) async => http.Response('no such user', 401)),
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('401 - no such user'),
        ),
      ),
    );
  });

  testWidgets('a server that never answers times out after 10 s', (
    tester,
  ) async {
    // testWidgets runs on fake time, so the 10 s pass at once.
    Object? error;
    unawaited(
      _jwt((_) => Completer<http.Response>().future).then<void>(
        (_) {},
        onError: (Object e) {
          error = e;
        },
      ),
    );

    await tester.pump(const Duration(seconds: 9));
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(error, isA<TimeoutException>());
  });
}
