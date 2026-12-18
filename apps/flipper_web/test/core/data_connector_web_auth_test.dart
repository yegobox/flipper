import 'dart:async';
import 'dart:convert';

import 'package:flipper_models/data_connector_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_payments/flipper_payments.dart'
    show setDefaultPaymentsHttpClient;
import 'package:flipper_web/core/data_connector_web_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Tokens live in memory for the life of the page, so the thing that has to
/// be right is when they are thrown away. Sign-out does not reload the tab,
/// and refresh tokens rotate rather than lapsing, so a credential that
/// survives a sign-out survives indefinitely — into the next user's session.
void main() {
  // Our own connector, the only host the session may go to.
  const base = 'https://prod.api.yegobox.com/';
  // A host a branch's EBM URL could name.
  const foreign = 'https://connector.invalid/';

  String tokenResponse(String access, String refresh) => jsonEncode({
    'deviceId': 'dev-1',
    'accessToken': access,
    'refreshToken': refresh,
    'expiresIn': 900,
  });

  late StreamController<String?> identity;

  setUp(() {
    identity = StreamController<String?>.broadcast();
    WhatsAppWebSessionAuth.debugReset();
  });
  tearDown(() => identity.close());

  DataConnectorWebAuth build(http.Client client, {String? Function()? token}) =>
      DataConnectorWebAuth(
        client: client,
        identityChanges: identity.stream,
        currentIdentityToken: token ?? () => 'supabase-user-a',
      );

  test(
    'WhatsApp web auth exchanges only with the first-party connector',
    () async {
      var calls = 0;
      var identity = 'first-user';
      final auth = WhatsAppWebSessionAuth(
        branch: 'demo-branch',
        identityToken: () => identity,
        userId: () async => 'flipper-user',
        client: MockClient((req) async {
          calls++;
          expect(req.url.path, '/auth/whatsapp-web');
          expect(req.followRedirects, isFalse);
          expect(jsonDecode(req.body), {
            'branchId': 'demo-branch',
            'supabaseAccessToken': identity,
            'userId': 'flipper-user',
          });
          return http.Response(
            jsonEncode({'accessToken': 'wa-$calls', 'expiresIn': 120}),
            200,
          );
        }),
      );
      expect(await auth.authHeaders(baseUrl: foreign), isEmpty);
      expect(calls, 0);
      const origin = 'https://prod.api.yegobox.com';
      expect(await auth.authHeaders(baseUrl: origin), {
        'Authorization': 'Bearer wa-1',
      });
      expect(await auth.authHeaders(baseUrl: origin), {
        'Authorization': 'Bearer wa-1',
      });
      identity = 'second-user';
      expect(await auth.authHeaders(baseUrl: origin), {
        'Authorization': 'Bearer wa-2',
      });
    },
  );

  test(
    'WhatsApp web auth reads a refusal or a bad reply as an error',
    () async {
      const origin = 'https://prod.api.yegobox.com';
      for (final (status, body, code) in [
        (401, '{}', WhatsAppSetupErrorCode.signIn),
        (403, '{}', WhatsAppSetupErrorCode.forbidden),
        (503, '{}', WhatsAppSetupErrorCode.unavailable),
        (200, '{"accessToken": ""}', WhatsAppSetupErrorCode.unavailable),
        (200, '<html>bad gateway</html>', WhatsAppSetupErrorCode.unavailable),
        (200, '', WhatsAppSetupErrorCode.unavailable),
      ]) {
        final auth = WhatsAppWebSessionAuth(
          branch: 'demo-branch',
          identityToken: () => 'user',
          userId: () async => null,
          client: MockClient((req) async {
            expect(jsonDecode(req.body), isNot(contains('userId')));
            return http.Response(body, status);
          }),
        );
        await expectLater(
          auth.authHeaders(baseUrl: origin),
          throwsA(
            isA<WhatsAppSetupError>().having((e) => e.code, 'code', code),
          ),
        );
      }
    },
  );

  group('first-party connector', () {
    test('only our https hosts count', () {
      for (final url in [
        'https://prod.api.yegobox.com',
        'https://prod.api.yegobox.com/',
        'https://prod.api.yegobox.com:443/v2',
        'https://data-connector.yegobox.com',
        'https://PROD.API.yegobox.com',
      ]) {
        expect(isFirstPartyConnector(Uri.parse(url)), isTrue, reason: url);
      }
      for (final url in [
        'http://prod.api.yegobox.com',
        'https://prod.api.yegobox.com:8443',
        'https://user:pw@prod.api.yegobox.com',
        'https://prod.api.yegobox.com.evil.example',
        'https://connector.invalid',
        // Uri.origin throws on these two; the check must not.
        'https:///',
        'prod.api.yegobox.com',
      ]) {
        expect(isFirstPartyConnector(Uri.parse(url)), isFalse, reason: url);
      }
    });

    test('the web WhatsApp transport serves only our connector', () {
      expect(whatsappWebClient(foreign, 'demo-branch'), isNull);
      expect(whatsappWebClient('https:///', 'demo-branch'), isNull);
      expect(
        whatsappWebClient(base, 'demo-branch'),
        isA<DataConnectorClient>(),
      );
    });

    test('registering puts the web auth and transport in place', () {
      addTearDown(() {
        setDataConnectorAuth(null);
        whatsappWebTransport = null;
        setDefaultPaymentsHttpClient(null);
      });
      final auth = build(MockClient((_) async => http.Response('', 500)));
      registerDataConnectorWebAuth(auth: auth);
      expect(dataConnectorAuth, same(auth));
      expect(whatsappWebTransport, isNotNull);
      expect(whatsappWebTransport!(foreign, 'demo-branch'), isNull);
    });

    test('another host gets no enrolment and no session', () async {
      var calls = 0;
      final auth = build(
        MockClient((req) async {
          calls++;
          return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
        }),
      );
      expect(await auth.authHeaders(baseUrl: foreign), isEmpty);
      expect(await auth.authHeaders(baseUrl: 'https:///'), isEmpty);
      expect(await auth.authHeaders(baseUrl: 'http://[::1'), isEmpty);
      expect(calls, 0);
      expect(await auth.authHeaders(baseUrl: base), {
        'Authorization': 'Bearer acc-1',
      });
      expect(calls, 1);
    });

    test('a debug build still enrols with a local connector', () async {
      final hosts = <String>[];
      final auth = build(
        MockClient((req) async {
          hosts.add(req.url.host);
          return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
        }),
      );
      expect(await auth.authHeaders(baseUrl: 'http://localhost:8084'), {
        'Authorization': 'Bearer acc-1',
      });
      expect(hosts, ['localhost']);
    });
  });

  group('WhatsApp web token', () {
    const branch = 'demo-branch';
    String waToken(int n) =>
        jsonEncode({'accessToken': 'wa-$n', 'expiresIn': 120});

    test('is exchanged once per branch, however many clients ask', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response(waToken(calls), 200);
      });
      WhatsAppWebSessionAuth auth() => WhatsAppWebSessionAuth(
        branch: branch,
        client: client,
        identityToken: () => 'user',
        userId: () async => null,
      );
      // whatsappBranch() builds a new client for every poll and send.
      expect(await auth().authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-1',
      });
      expect(await auth().authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-1',
      });
      expect(calls, 1);

      // Another branch has its own token.
      final other = WhatsAppWebSessionAuth(
        branch: 'other-branch',
        client: client,
        identityToken: () => 'user',
        userId: () async => null,
      );
      expect(await other.authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-2',
      });

      // A refused token is exchanged again, once, for every client.
      await auth().invalidateAccessToken();
      expect(await auth().authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-3',
      });
      expect(await auth().authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-3',
      });
      expect(calls, 3);
    });

    test('clients asking at once share one exchange', () async {
      var calls = 0;
      final release = Completer<void>();
      final client = MockClient((req) async {
        calls++;
        await release.future;
        return http.Response(waToken(calls), 200);
      });
      WhatsAppWebSessionAuth auth() => WhatsAppWebSessionAuth(
        branch: branch,
        client: client,
        identityToken: () => 'user',
        userId: () async => null,
      );
      final a = auth().authHeaders(baseUrl: base);
      final b = auth().authHeaders(baseUrl: base);
      await pumpEventQueue();
      release.complete();
      expect(await Future.wait([a, b]), [
        {'Authorization': 'Bearer wa-1'},
        {'Authorization': 'Bearer wa-1'},
      ]);
      expect(calls, 1);
    });

    test('a sign-out drops every branch token', () async {
      var calls = 0;
      String? identity = 'user';
      final client = MockClient((req) async {
        calls++;
        return http.Response(waToken(calls), 200);
      });
      final auth = WhatsAppWebSessionAuth(
        branch: branch,
        client: client,
        identityToken: () => identity,
        userId: () async => null,
      );
      await auth.authHeaders(baseUrl: base);
      identity = null;
      expect(await auth.authHeaders(baseUrl: base), isEmpty);
      // The same user signing back in gets a fresh exchange.
      identity = 'user';
      expect(await auth.authHeaders(baseUrl: base), {
        'Authorization': 'Bearer wa-2',
      });
      expect(calls, 2);
    });

    test('a session that changed mid-exchange keeps nothing', () async {
      var identity = 'first-user';
      final client = MockClient((req) async {
        identity = 'second-user';
        return http.Response(waToken(1), 200);
      });
      final auth = WhatsAppWebSessionAuth(
        branch: branch,
        client: client,
        identityToken: () => identity,
        userId: () async => null,
      );
      await expectLater(
        auth.authHeaders(baseUrl: base),
        throwsA(
          isA<WhatsAppSetupError>().having(
            (e) => e.code,
            'code',
            WhatsAppSetupErrorCode.signIn,
          ),
        ),
      );
    });
  });

  test('enrols once and reuses the cached token', () async {
    var calls = 0;
    final auth = build(
      MockClient((req) async {
        calls++;
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      }),
    );

    expect(await auth.authHeaders(baseUrl: base), {
      'Authorization': 'Bearer acc-1',
    });
    expect(await auth.authHeaders(baseUrl: base), {
      'Authorization': 'Bearer acc-1',
    });
    expect(calls, 1);
  });

  test('a stable per-tab installId survives re-enrolment', () async {
    // The connector keys its device row on (installId, userId). Echoing the
    // server's deviceId back, or minting a fresh timestamp each time, opens a
    // new row on every re-enrolment.
    final installIds = <String?>[];
    final auth = build(
      MockClient((req) async {
        if (req.url.path == '/auth/token') {
          return http.Response('{"error":"dead"}', 401);
        }
        installIds.add(jsonDecode(req.body)['installId'] as String?);
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      }),
    );

    await auth.authHeaders(baseUrl: base);
    await auth.invalidateAccessToken();
    await auth.authHeaders(baseUrl: base);

    expect(installIds.length, 2);
    expect(installIds.first, isNotNull);
    expect(installIds[1], installIds.first);
  });

  test('signing out drops the cached credentials', () async {
    // The leak: without this the next user on the same tab inherits these.
    var enrolments = 0;
    final auth = build(
      MockClient((req) async {
        if (req.url.path == '/auth/enroll') enrolments++;
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      }),
    );

    expect(await auth.authHeaders(baseUrl: base), isNotEmpty);

    identity.add(null);
    await pumpEventQueue();

    // Still cached would mean the credentials outlived the session.
    expect(await auth.authHeaders(baseUrl: base), isNotEmpty);
    expect(enrolments, 2, reason: 'must enrol afresh, not reuse');
  });

  test('a different user does not inherit the previous tokens', () async {
    final seenIdentityTokens = <String?>[];
    var identityToken = 'supabase-user-a';
    final auth = build(
      MockClient((req) async {
        if (req.url.path == '/auth/enroll') {
          seenIdentityTokens.add(
            jsonDecode(req.body)['supabaseAccessToken'] as String?,
          );
        }
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      }),
      token: () => identityToken,
    );

    await auth.authHeaders(baseUrl: base);

    identityToken = 'supabase-user-b';
    identity.add('user-b');
    await pumpEventQueue();
    await auth.authHeaders(baseUrl: base);

    expect(seenIdentityTokens, ['supabase-user-a', 'supabase-user-b']);
  });

  test('a sign-out mid-enrolment does not restore the credentials', () async {
    // The in-flight guard. An enrolment that started under user A must not
    // write its result back after A has signed out.
    final auth = build(
      MockClient((req) async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return http.Response(tokenResponse('acc-a', 'ref-a'), 200);
      }),
      token: () => 'supabase-user-a',
    );

    final pending = auth.authHeaders(baseUrl: base);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    identity.add(null);
    await pending;

    // Whatever that attempt returned, nothing may remain cached for the
    // session that has since ended.
    expect(auth.debugHasCachedToken, isFalse);
  });

  test('a 401 during a refresh does not start a second refresh', () async {
    // Refresh tokens rotate; presenting a retired one reads as theft and
    // gets the device revoked.
    final presented = <String?>[];
    var first = true;
    final auth = build(
      MockClient((req) async {
        if (req.url.path == '/auth/token') {
          presented.add(jsonDecode(req.body)['refreshToken'] as String?);
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final n = first ? 'ref-1' : 'ref-2';
        first = false;
        return http.Response(tokenResponse('acc-1', n), 200);
      }),
    );

    await auth.authHeaders(baseUrl: base);
    await auth.invalidateAccessToken();

    final a = auth.authHeaders(baseUrl: base);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await auth.invalidateAccessToken();
    final b = auth.authHeaders(baseUrl: base);
    await Future.wait([a, b]);

    expect(presented, ['ref-1'], reason: 'ref-1 presented exactly once');
  });
}
