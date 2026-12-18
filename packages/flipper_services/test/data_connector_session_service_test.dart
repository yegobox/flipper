import 'dart:convert';
import 'dart:io';

import 'package:flipper_services/data_connector_session_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final now = DateTime(2026, 9, 23, 12, 0, 0);

  String at(Duration fromNow) => '${now.add(fromNow).millisecondsSinceEpoch}';

  group('token lifecycle', _lifecycleTests);

  group('branch claim', () {
    test('reads brid from the token', () {
      expect(
        DataConnectorSessionService.branchClaimOf(_jwt({'brid': ' b1 '})),
        'b1',
      );
    });

    test('a token without brid has an empty claim', () {
      expect(DataConnectorSessionService.branchClaimOf(_jwt({'sub': 'u'})), '');
      expect(
        DataConnectorSessionService.branchClaimOf(_jwt({'brid': null})),
        '',
      );
    });

    test('anything that is not a JWT has no answer', () {
      expect(DataConnectorSessionService.branchClaimOf('acc-1'), isNull);
      expect(DataConnectorSessionService.branchClaimOf('a.%%%.c'), isNull);
      final list = base64Url.encode(utf8.encode('[1]'));
      expect(DataConnectorSessionService.branchClaimOf('h.$list.s'), isNull);
    });
  });

  group('access token freshness', () {
    test('a token with plenty of life left is fresh', () {
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: at(const Duration(minutes: 14)),
          now: now,
        ),
        isTrue,
      );
    });

    test('a token inside the skew window is already stale', () {
      // Access tokens last 15 minutes and requests take time; treating the
      // last two minutes as dead avoids a token expiring mid-flight.
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: at(const Duration(minutes: 1)),
          now: now,
        ),
        isFalse,
      );
    });

    test('an expired token is stale', () {
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: at(const Duration(minutes: -1)),
          now: now,
        ),
        isFalse,
      );
    });

    test('a missing expiry is stale, not fresh', () {
      // Failing the other way would send a token we cannot reason about.
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: null,
          now: now,
        ),
        isFalse,
      );
    });

    test('an unparseable expiry is stale', () {
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: 'not-a-number',
          now: now,
        ),
        isFalse,
      );
    });

    test('exactly at the skew boundary is stale', () {
      expect(
        DataConnectorSessionService.isAccessTokenFresh(
          expiresAtEpochMs: at(const Duration(minutes: 2)),
          now: now,
        ),
        isFalse,
      );
    });
  });
}

/// In-memory stand-in for preferences + Firebase.
class _FakeEnv implements DataConnectorSessionEnv {
  _FakeEnv({
    this.proof = const {'firebaseIdToken': 'fb-token'},
    this.userId = 'user-uuid-1',
  });

  final Map<String, String> store = {};
  final Map<String, String>? proof;

  @override
  String? userId;

  @override
  String? read(String key) => store[key];

  @override
  Future<void> write(String key, String value) async => store[key] = value;

  /// `thisDeviceId`. Null on Android and iOS, where it is never written.
  @override
  String? installId = 'install-1';

  @override
  String? get businessId => 'biz-1';

  @override
  String? branchId = 'branch-1';

  @override
  Future<Map<String, String>?> identityProof() async => proof;
}

void _lifecycleTests() {
  late _FakeEnv env;

  setUp(() {
    env = _FakeEnv();
    DataConnectorSessionService.env = env;
    DataConnectorSessionService.forgetRebindAttempt();
  });

  tearDown(() async {
    DataConnectorSessionService.testClient = null;
    DataConnectorSessionService.env = const ProxyServiceSessionEnv();
  });

  String tokenResponse(String access, String refresh) => jsonEncode({
    'deviceId': 'dev-1',
    'accessToken': access,
    'refreshToken': refresh,
    'expiresIn': 900,
  });

  test('enrols on first use and stores both tokens', () async {
    final paths = <String>[];
    DataConnectorSessionService.testClient = MockClient((req) async {
      paths.add(req.url.path);
      return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
    });

    final token = await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(token, 'acc-1');
    expect(paths, ['/auth/enroll']);
    expect(env.store['dataConnectorRefreshToken'], 'ref-1');
    expect(env.store['dataConnectorDeviceId'], 'dev-1');
  });

  test(
    'enrolment sends the Flipper user id, not just the Firebase token',
    () async {
      // The connector cannot resolve a Firebase uid to a Flipper user on its
      // own -- no existing users row carries one -- so omitting this makes
      // every enrolment fail with "identity mismatch".
      Map<String, dynamic>? sent;
      DataConnectorSessionService.testClient = MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      });

      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(sent?['userId'], 'user-uuid-1');
      expect(sent?['firebaseIdToken'], 'fb-token');
      expect(sent?['businessId'], 'biz-1');
      expect(sent?['installId'], 'install-1');
    },
  );

  group('install id', () {
    Future<Map<String, dynamic>?> enrolAndCapture() async {
      Map<String, dynamic>? sent;
      DataConnectorSessionService.testClient = MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
      });
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );
      return sent;
    }

    test('a phone with no thisDeviceId still enrols', () async {
      // The regression: phones never write thisDeviceId, so enrolment was
      // skipped and every connector call went out bare and got 401.
      env.installId = null;

      final sent = await enrolAndCapture();

      final installId = sent?['installId'] as String?;
      expect(installId, isNotNull);
      expect(
        installId,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(env.store['dataConnectorInstallId'], installId);
    });

    test('the minted id survives a reset and is reused', () async {
      // A new id per enrolment would give the server a new device row on
      // every logout or branch switch.
      env.installId = null;
      final first = await enrolAndCapture();
      await DataConnectorSessionService.reset();
      final second = await enrolAndCapture();

      expect(second?['installId'], first?['installId']);
    });

    test('a minted id wins over a thisDeviceId that appears later', () async {
      env.installId = null;
      final first = await enrolAndCapture();
      await DataConnectorSessionService.reset();
      env.installId = 'desktop-device-row';
      final second = await enrolAndCapture();

      expect(second?['installId'], first?['installId']);
    });

    test('desktop keeps using thisDeviceId when nothing was minted', () async {
      final sent = await enrolAndCapture();

      expect(sent?['installId'], 'install-1');
      expect(env.store.containsKey('dataConnectorInstallId'), isFalse);
    });
  });

  test('a cached, still-fresh token is reused without a call', () async {
    var calls = 0;
    DataConnectorSessionService.testClient = MockClient((req) async {
      calls++;
      return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
    });

    await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );
    await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(calls, 1);
  });

  group('a session enrolled before the till had a branch', () {
    void storeSession(String access) {
      env.store['dataConnectorAccessToken'] = access;
      env.store['dataConnectorAccessExpiresAt'] =
          '${DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch}';
      env.store['dataConnectorRefreshToken'] = 'ref-old';
    }

    test('enrols once more, with the branch, and uses the new token', () async {
      storeSession(_jwt({'sub': 'user-uuid-1', 'bid': 'biz-1'}));
      final sent = <Map<String, dynamic>>[];
      DataConnectorSessionService.testClient = MockClient((req) async {
        expect(req.url.path, '/auth/enroll');
        sent.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(tokenResponse('acc-new', 'ref-new'), 200);
      });

      final first = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );
      final second = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(first, 'acc-new');
      expect(second, 'acc-new');
      expect(sent, hasLength(1));
      expect(sent.single['branchId'], 'branch-1');
      expect(env.store['dataConnectorRefreshToken'], 'ref-new');
    });

    test(
      'keeps the old session when enrolling fails, and tries once',
      () async {
        final old = _jwt({'sub': 'user-uuid-1'});
        storeSession(old);
        var calls = 0;
        DataConnectorSessionService.testClient = MockClient((req) async {
          calls++;
          return http.Response('{"error":"down"}', 503);
        });

        for (var i = 0; i < 3; i++) {
          final token = await DataConnectorSessionService.ensureAccessToken(
            baseUrl: 'https://c.invalid/',
          );
          expect(token, old);
        }
        expect(calls, 1);
        expect(env.store['dataConnectorRefreshToken'], 'ref-old');
      },
    );

    test(
      'refreshes when enrolling fails and the old token has run out',
      () async {
        storeSession(_jwt({'sub': 'user-uuid-1'}));
        env.store['dataConnectorAccessExpiresAt'] = '0';
        final paths = <String>[];
        DataConnectorSessionService.testClient = MockClient((req) async {
          paths.add(req.url.path);
          if (req.url.path == '/auth/enroll') {
            return http.Response('{"error":"down"}', 503);
          }
          return http.Response(tokenResponse('acc-refreshed', 'ref-2'), 200);
        });

        final token = await DataConnectorSessionService.ensureAccessToken(
          baseUrl: 'https://c.invalid/',
        );

        expect(token, 'acc-refreshed');
        expect(paths, ['/auth/enroll', '/auth/token']);
      },
    );

    test(
      'a call before the user id lands does not use up the re-enrolment',
      () async {
        final old = _jwt({'sub': 'user-uuid-1'});
        storeSession(old);
        env.userId = null;
        final sent = <Map<String, dynamic>>[];
        DataConnectorSessionService.testClient = MockClient((req) async {
          sent.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(tokenResponse('acc-new', 'ref-new'), 200);
        });

        // Boot: the branch is known, the user id isn't written yet.
        final early = await DataConnectorSessionService.ensureAccessToken(
          baseUrl: 'https://c.invalid/',
        );
        expect(early, old);
        expect(sent, isEmpty);

        env.userId = 'user-uuid-1';
        final bound = await DataConnectorSessionService.ensureAccessToken(
          baseUrl: 'https://c.invalid/',
        );
        expect(bound, 'acc-new');
        expect(sent, hasLength(1));
        expect(sent.single['branchId'], 'branch-1');
      },
    );

    test('a reset during the enrolment hands back nothing', () async {
      storeSession(_jwt({'sub': 'user-uuid-1'}));
      DataConnectorSessionService.testClient = MockClient((req) async {
        await DataConnectorSessionService.reset();
        return http.Response('{"error":"down"}', 503);
      });

      final token = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(token, isNull);
    });

    test('a token that carries a branch is used as it is', () async {
      final bound = _jwt({'sub': 'user-uuid-1', 'brid': 'branch-1'});
      storeSession(bound);
      DataConnectorSessionService.testClient = MockClient((req) async {
        fail('no call expected, got ${req.url.path}');
      });

      final token = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(token, bound);
    });

    test('a till that has no branch yet keeps its session', () async {
      env.branchId = null;
      final unbound = _jwt({'sub': 'user-uuid-1'});
      storeSession(unbound);
      DataConnectorSessionService.testClient = MockClient((req) async {
        fail('no call expected, got ${req.url.path}');
      });

      final token = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(token, unbound);
    });
  });

  test('concurrent callers trigger exactly one enrolment', () async {
    // The load-bearing one. Refresh tokens rotate, so parallel refreshes
    // would make the losers present a retired token — which the server reads
    // as theft and answers by revoking the device.
    var calls = 0;
    DataConnectorSessionService.testClient = MockClient((req) async {
      calls++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
    });

    final results = await Future.wait(
      List.generate(
        10,
        (_) => DataConnectorSessionService.ensureAccessToken(
          baseUrl: 'https://c.invalid/',
        ),
      ),
    );

    expect(calls, 1);
    expect(results.every((t) => t == 'acc-1'), isTrue);
  });

  test('refreshes with the stored token rather than re-enrolling', () async {
    final paths = <String>[];
    env.store['dataConnectorRefreshToken'] = 'ref-old';
    DataConnectorSessionService.testClient = MockClient((req) async {
      paths.add(req.url.path);
      return http.Response(tokenResponse('acc-2', 'ref-new'), 200);
    });

    final token = await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(token, 'acc-2');
    expect(paths, ['/auth/token']);
    // The rotated token must be persisted, or the device is stranded.
    expect(env.store['dataConnectorRefreshToken'], 'ref-new');
  });

  test('a rejected refresh falls back to re-enrolment', () async {
    final paths = <String>[];
    env.store['dataConnectorRefreshToken'] = 'ref-dead';
    DataConnectorSessionService.testClient = MockClient((req) async {
      paths.add(req.url.path);
      if (req.url.path == '/auth/token') {
        return http.Response('{"error":"reused"}', 401);
      }
      return http.Response(tokenResponse('acc-3', 'ref-3'), 200);
    });

    final token = await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    // Recovery, not logout: a dead refresh token must not sign the user out.
    expect(token, 'acc-3');
    expect(paths, ['/auth/token', '/auth/enroll']);
  });

  test('returns null when nobody is signed in', () async {
    DataConnectorSessionService.env = _FakeEnv(proof: null);
    DataConnectorSessionService.testClient = MockClient((req) async {
      fail('must not call the connector without an identity');
    });

    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      isNull,
    );
  });

  test('defers enrolment until the Flipper user id is known', () async {
    // Before session setup writes the id, a Firebase enrolment can only be
    // refused. It must not be sent, and must go through once the id lands.
    final pending = _FakeEnv(userId: null);
    DataConnectorSessionService.env = pending;
    Map<String, dynamic>? sent;
    DataConnectorSessionService.testClient = MockClient((req) async {
      sent = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response(tokenResponse('acc-1', 'ref-1'), 200);
    });

    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      isNull,
    );
    expect(sent, isNull);

    pending.userId = 'user-uuid-1';
    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      'acc-1',
    );
    expect(sent?['userId'], 'user-uuid-1');
  });

  test('a 401 during a refresh does not start a second refresh', () async {
    // The revocation race. A parallel request 401s while a refresh is in
    // flight; if `invalidateAccessToken` drops the shared future, the next
    // caller refreshes again with the same rotating token, the server sees a
    // retired token replayed, and it revokes the whole device.
    final bodies = <String>[];
    env.store['dataConnectorRefreshToken'] = 'ref-old';
    DataConnectorSessionService.testClient = MockClient((req) async {
      bodies.add(req.body);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return http.Response(tokenResponse('acc-2', 'ref-new'), 200);
    });

    final first = DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );
    // Let the refresh get in flight, then simulate the 401 handler.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await DataConnectorSessionService.invalidateAccessToken();
    final second = DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(await first, 'acc-2');
    expect(await second, 'acc-2');
    expect(bodies.length, 1, reason: 'ref-old must be presented exactly once');
    expect(jsonDecode(bodies.single)['refreshToken'], 'ref-old');
  });

  test('a network error during refresh keeps the refresh token', () async {
    // Offline is not a rejection. Discarding the token here would force a
    // re-enrolment, which needs a live Firebase user the device may not have.
    env.store['dataConnectorRefreshToken'] = 'ref-keep';
    DataConnectorSessionService.testClient = MockClient((req) async {
      throw const SocketException('offline');
    });

    final token = await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(token, isNull);
    expect(env.store['dataConnectorRefreshToken'], 'ref-keep');
  });

  test('a network error during refresh does not try to enrol', () async {
    env.store['dataConnectorRefreshToken'] = 'ref-keep';
    final paths = <String>[];
    DataConnectorSessionService.testClient = MockClient((req) async {
      paths.add(req.url.path);
      throw const SocketException('offline');
    });

    await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(paths, ['/auth/token']);
  });

  for (final status in [500, 502, 503, 429]) {
    test('a $status from refresh keeps the token and does not enrol', () async {
      // The connector restarting or losing Supabase answers 5xx. That is an
      // outage, not a verdict on the token: wiping it and re-enrolling
      // against the same outage left phones with no token at all.
      env.store['dataConnectorRefreshToken'] = 'ref-keep';
      final paths = <String>[];
      DataConnectorSessionService.testClient = MockClient((req) async {
        paths.add(req.url.path);
        return http.Response('{"error":"refresh lookup failed"}', status);
      });

      final token = await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      );

      expect(token, isNull);
      expect(paths, ['/auth/token']);
      expect(env.store['dataConnectorRefreshToken'], 'ref-keep');
    });
  }

  test('the kept token renews once the connector recovers', () async {
    env.store['dataConnectorRefreshToken'] = 'ref-keep';
    var down = true;
    DataConnectorSessionService.testClient = MockClient((req) async {
      if (down) return http.Response('{"error":"down"}', 503);
      expect(jsonDecode(req.body)['refreshToken'], 'ref-keep');
      return http.Response(tokenResponse('acc-2', 'ref-new'), 200);
    });

    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      isNull,
    );
    down = false;
    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      'acc-2',
    );
  });

  test('reset clears every credential, for a branch switch', () async {
    // The token carries branch and business claims, so one minted for the
    // old branch would ask the server for the wrong tenant.
    DataConnectorSessionService.testClient = MockClient(
      (req) async => http.Response(tokenResponse('acc-1', 'ref-1'), 200),
    );
    await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );
    expect(env.store['dataConnectorRefreshToken'], 'ref-1');

    await DataConnectorSessionService.reset();

    expect(env.store['dataConnectorAccessToken'], isEmpty);
    expect(env.store['dataConnectorAccessExpiresAt'], isEmpty);
    expect(env.store['dataConnectorRefreshToken'], isEmpty);
    // The install id survives: it identifies the device, not the session.
    expect(env.store['dataConnectorDeviceId'], 'dev-1');
  });

  test('a reset during enrolment discards the old-branch token', () async {
    // Branch switch calls reset(). An enrolment already in flight was minted
    // against the previous branch, so letting it persist would leave every
    // later call reading an old-branch token back out of storage.
    DataConnectorSessionService.testClient = MockClient((req) async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return http.Response(tokenResponse('acc-old', 'ref-old'), 200);
    });

    final pending = DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await DataConnectorSessionService.reset();

    expect(await pending, isNull, reason: 'must not hand back a dead token');
    expect(env.store['dataConnectorAccessToken'] ?? '', isEmpty);
    expect(env.store['dataConnectorRefreshToken'] ?? '', isEmpty);
  });

  test('a reset during a refresh discards the rotated token', () async {
    env.store['dataConnectorRefreshToken'] = 'ref-old';
    DataConnectorSessionService.testClient = MockClient((req) async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return http.Response(tokenResponse('acc-old', 'ref-rotated'), 200);
    });

    final pending = DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await DataConnectorSessionService.reset();

    expect(await pending, isNull);
    expect(env.store['dataConnectorRefreshToken'] ?? '', isEmpty);
  });

  test('a reset does not block the next branch from enrolling', () async {
    // The guard must not wedge the service: after the switch settles, the
    // very next call has to be able to get a token for the new branch.
    DataConnectorSessionService.testClient = MockClient(
      (req) async => http.Response(tokenResponse('acc-new', 'ref-new'), 200),
    );

    await DataConnectorSessionService.reset();
    final token = await DataConnectorSessionService.ensureAccessToken(
      baseUrl: 'https://c.invalid/',
    );

    expect(token, 'acc-new');
    expect(env.store['dataConnectorRefreshToken'], 'ref-new');
  });

  test('a network failure yields null instead of throwing', () async {
    // POS must keep working when the connector is unreachable.
    DataConnectorSessionService.testClient = MockClient((req) async {
      throw const SocketException('offline');
    });

    expect(
      await DataConnectorSessionService.ensureAccessToken(
        baseUrl: 'https://c.invalid/',
      ),
      isNull,
    );
  });

  test(
    'authHeaders is empty rather than absent when unauthenticated',
    () async {
      DataConnectorSessionService.env = _FakeEnv(proof: null);
      final headers = await DataConnectorSessionService.authHeaders(
        baseUrl: 'https://c.invalid/',
      );
      expect(headers, isEmpty);
    },
  );
}

/// An unsigned JWT with [claims]; the client never checks the signature.
String _jwt(Map<String, dynamic> claims) {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode(claims)))
      .replaceAll('=', '');
  return 'h.$payload.s';
}
