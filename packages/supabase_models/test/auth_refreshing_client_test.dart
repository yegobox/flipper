import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_models/brick/repository/auth_refreshing_client.dart';

/// Records what actually reached the wire.
class _RecordingClient extends http.BaseClient {
  final List<http.BaseRequest> sent = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sent.add(request);
    return http.StreamedResponse(const Stream.empty(), 200, request: request);
  }
}

class _FakeTokenSource implements AccessTokenSource {
  QueuedAuth? auth;
  int refreshCount = 0;

  _FakeTokenSource({this.auth});

  factory _FakeTokenSource.signedInAs(String userId) => _FakeTokenSource(
        auth: (accessToken: 'fresh-$userId', userId: userId),
      );

  @override
  String? get currentUserId => auth?.userId;

  @override
  Future<QueuedAuth?> current() async {
    refreshCount++;
    return auth;
  }

  /// What [refreshAfterRejection] hands out; `null` = the refresh failed.
  QueuedAuth? afterRejection;
  int rejectionRefreshes = 0;
  String? lastRejectedToken;

  @override
  Future<QueuedAuth?> refreshAfterRejection(String rejectedToken) async {
    rejectionRefreshes++;
    lastRejectedToken = rejectedToken;
    return afterRejection;
  }
}

/// Answers each request with the next scripted reply, or throws it.
class _ScriptedClient extends http.BaseClient {
  final List<Object> replies;
  final List<http.BaseRequest> sent = [];

  _ScriptedClient(this.replies);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sent.add(request);
    final next = replies.removeAt(0);
    if (next is Exception) throw next;
    final (status, body) = next as (int, String);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: request,
    );
  }
}

const _jwtExpired =
    '{"code":"PGRST303","details":null,"hint":null,"message":"JWT expired"}';

void main() {
  const anonKey = 'anon-key';
  const restUrl = 'https://project.supabase.co/rest/v1/logs?id=eq.abc';

  late _RecordingClient inner;

  setUp(() => inner = _RecordingClient());

  http.Request request(String url, {String method = 'POST', String? queuedBy}) {
    final req = http.Request(method, Uri.parse(url))
      ..headers['Authorization'] = 'Bearer stale-token';
    if (queuedBy != null) req.headers[enqueuedUserHeader] = queuedBy;
    return req;
  }

  group('token refresh', () {
    test('replaces the stale token captured when the job was queued', () async {
      final client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      await client.send(request(restUrl));

      expect(inner.sent.single.headers['Authorization'], 'Bearer fresh-user-a');
      expect(inner.sent.single.headers['apikey'], anonKey);
    });
  });

  group('cross-user replay', () {
    test('drops a job queued by a different user', () async {
      final client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-b'),
      );

      final response = await client.send(request(restUrl, queuedBy: 'user-a'));

      expect(response.statusCode, 403,
          reason: 'must be outside reattemptForStatusCodes so it is discarded');
      expect(inner.sent, isEmpty,
          reason: "user A's write must not be committed as user B");
    });

    test('sends a job queued by the same user, without leaking the stamp',
        () async {
      final client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      await client.send(request(restUrl, queuedBy: 'user-a'));

      expect(inner.sent, hasLength(1));
      expect(inner.sent.single.headers.containsKey(enqueuedUserHeader), isFalse,
          reason: 'the stamp is internal and must not reach Supabase');
    });

    test('sends untagged jobs queued before uid tagging existed', () async {
      final client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-b'),
      );

      await client.send(request(restUrl));

      expect(inner.sent, hasLength(1),
          reason: 'pre-existing queue rows must not be discarded wholesale');
    });
  });

  group('with no session', () {
    late AuthRefreshingClient client;

    setUp(() {
      client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource(),
      );
    });

    test('holds PostgREST writes instead of sending them unauthenticated',
        () async {
      final response = await client.send(request(restUrl));

      expect(response.statusCode, 503,
          reason: 'must be retryable so the queue keeps the job');
      expect(inner.sent, isEmpty);
    });

    test('holds rather than drops a tagged job', () async {
      final response = await client.send(request(restUrl, queuedBy: 'user-a'));

      expect(response.statusCode, 503,
          reason: 'user A may sign back in; the write should survive');
    });

    test('synthesized body parses as a PostgREST error', () async {
      final response = await client.send(request(restUrl));
      final body = await response.stream.bytesToString();

      expect(
        jsonDecode(body),
        containsPair('message', 'No active Supabase session'),
      );
    });

    test('holds storage and functions writes too', () async {
      for (final path in ['/storage/v1/object/x', '/functions/v1/x']) {
        final response =
            await client.send(request('https://project.supabase.co$path'));
        expect(response.statusCode, 503, reason: path);
      }
      expect(inner.sent, isEmpty);
    });
  });

  group('passthrough', () {
    late AuthRefreshingClient client;

    setUp(() {
      client = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );
    });

    test('forwards auth requests untouched', () async {
      await client
          .send(request('https://project.supabase.co/auth/v1/token?g=x'));

      expect(
        inner.sent.single.headers['Authorization'],
        'Bearer stale-token',
        reason: 'rewriting the token endpoint would break session refresh',
      );
    });

    test('forwards non-Supabase requests untouched', () async {
      await client.send(request('https://example.com/api/thing'));

      expect(inner.sent.single.headers['Authorization'], 'Bearer stale-token');
      expect(inner.sent.single.headers.containsKey('apikey'), isFalse);
    });
  });

  group('EnqueuedUserStampClient', () {
    test('tags writes with the signed-in uid', () async {
      final client = EnqueuedUserStampClient(
        inner,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      await client.send(request(restUrl));

      expect(inner.sent.single.headers[enqueuedUserHeader], 'user-a');
    });

    test('does not tag reads or auth calls', () async {
      final signedIn = EnqueuedUserStampClient(
        inner,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      await signedIn.send(request(restUrl, method: 'GET'));
      await signedIn
          .send(request('https://project.supabase.co/auth/v1/token?g=x'));

      expect(
        inner.sent.where((r) => r.headers.containsKey(enqueuedUserHeader)),
        isEmpty,
      );
    });

    test('tags signed-out writes with the reserved uid', () async {
      final signedOut = EnqueuedUserStampClient(
        inner,
        tokenSource: _FakeTokenSource(),
      );

      await signedOut.send(request(restUrl));

      expect(
        inner.sent.single.headers[enqueuedUserHeader],
        signedOutEnqueuedUser,
        reason: 'an unstamped write is indistinguishable from a legacy row',
      );
    });

    test('a signed-out write is dropped once someone signs in', () async {
      // The whole point of the reserved stamp: nobody inherits a write that
      // was created while no one was signed in.
      final queued = _RecordingClient();
      final stamped = EnqueuedUserStampClient(
        queued,
        tokenSource: _FakeTokenSource(),
      );
      await stamped.send(request(restUrl));

      final replay = AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-b'),
      );
      final response = await replay.send(queued.sent.single);

      expect(response.statusCode, 403,
          reason: 'must be outside reattemptForStatusCodes so it is discarded');
      expect(inner.sent, isEmpty);
    });

    test('round-trips through the queue into AuthRefreshingClient', () async {
      // The stamp is applied above the queue and read below it, so the two
      // halves must agree on the header.
      final stamped = EnqueuedUserStampClient(
        _RecordingClient(),
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );
      final outbound = request(restUrl);
      await stamped.send(outbound);

      // Simulate the queue serializing and replaying the headers verbatim.
      final replayed = http.Request('POST', outbound.url)
        ..headers.addAll(
            jsonDecode(jsonEncode(outbound.headers)).cast<String, String>());

      final response = await AuthRefreshingClient(
        inner,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-b'),
      ).send(replayed);

      expect(response.statusCode, 403);
      expect(inner.sent, isEmpty);
    });
  });

  group('unreachable', () {
    test('a PostgREST call that never got an answer names what failed',
        () async {
      final wire = _ScriptedClient([http.ClientException('Connection reset')]);
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      final response =
          await client.send(http.Request('GET', Uri.parse(restUrl)));
      final body = jsonDecode(await response.stream.bytesToString()) as Map;

      expect(response.statusCode, 503, reason: 'retryable: queued jobs stay');
      expect(body['code'], supabaseUnreachableCode);
      expect(body['message'], contains('ClientException'));
      expect(body['message'], contains('GET /rest/v1/logs'));
      expect(body['message'], isNot(contains('abc')),
          reason: 'no query string: it can carry customer values');
    });

    test('storage keeps the exception', () async {
      final wire = _ScriptedClient([http.ClientException('Connection reset')]);
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: _FakeTokenSource.signedInAs('user-a'),
      );

      await expectLater(
        client.send(http.Request(
          'GET',
          Uri.parse('https://project.supabase.co/storage/v1/object/x.png'),
        )),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('JWT expired', () {
    test('refreshes once and resends with the new token', () async {
      final wire = _ScriptedClient([(401, _jwtExpired), (201, '[]')]);
      final source = _FakeTokenSource.signedInAs('user-a')
        ..afterRejection = (accessToken: 'newer', userId: 'user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final request = http.Request('POST', Uri.parse(restUrl))
        ..body = '{"id":"abc"}';
      final response = await client.send(request);

      expect(response.statusCode, 201);
      expect(source.rejectionRefreshes, 1);
      expect(source.lastRejectedToken, 'fresh-user-a');
      expect(wire.sent, hasLength(2));
      final resent = wire.sent.last as http.Request;
      expect(resent.headers['Authorization'], 'Bearer newer');
      expect(resent.headers['apikey'], anonKey);
      expect(resent.body, '{"id":"abc"}');
    });

    test('never resends under a user who signed in meanwhile', () async {
      // The ownership check ran for user-a; committing the write with
      // user-b's token would make it user-b's, which no RLS policy catches.
      final wire = _ScriptedClient([(401, _jwtExpired)]);
      final source = _FakeTokenSource.signedInAs('user-a')
        ..afterRejection = (accessToken: 'b-token', userId: 'user-b');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final response = await client.send(
        http.Request('PATCH', Uri.parse(restUrl))..body = '{}',
      );

      expect(response.statusCode, 403,
          reason: 'dropped like any job queued by another user');
      expect(await response.stream.bytesToString(),
          contains('enqueued_by_other_user'));
      expect(wire.sent, hasLength(1));
    });

    test('resends at most once', () async {
      final wire = _ScriptedClient([(401, _jwtExpired), (401, _jwtExpired)]);
      final source = _FakeTokenSource.signedInAs('user-a')
        ..afterRejection = (accessToken: 'newer', userId: 'user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final response =
          await client.send(http.Request('GET', Uri.parse(restUrl)));

      expect(response.statusCode, 503, reason: 'retryable: the job stays');
      expect(await response.stream.bytesToString(), contains('jwt_expired'));
      expect(wire.sent, hasLength(2));
    });

    test('a different 401 on the resend is the server\'s answer', () async {
      const other = '{"code":"42501","message":"permission denied"}';
      final wire = _ScriptedClient([(401, _jwtExpired), (401, other)]);
      final source = _FakeTokenSource.signedInAs('user-a')
        ..afterRejection = (accessToken: 'newer', userId: 'user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final response =
          await client.send(http.Request('GET', Uri.parse(restUrl)));

      expect(response.statusCode, 401);
      expect(await response.stream.bytesToString(), other);
    });

    test('keeps a queued write when the refresh fails', () async {
      // A bare 401 is outside the offline queue's reattempt list: the queue
      // would delete a write the server never accepted.
      final wire = _ScriptedClient([(401, _jwtExpired)]);
      final source = _FakeTokenSource.signedInAs('user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final response = await client.send(
        http.Request('POST', Uri.parse(restUrl))..body = '{}',
      );

      expect(response.statusCode, 503, reason: 'in the reattempt list');
      expect(await response.stream.bytesToString(), contains('jwt_expired'));
      expect(source.rejectionRefreshes, 1);
      expect(wire.sent, hasLength(1));
    });

    test('other 401s are passed on untouched', () async {
      const other = '{"code":"42501","message":"permission denied"}';
      final wire = _ScriptedClient([(401, other)]);
      final source = _FakeTokenSource.signedInAs('user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final response =
          await client.send(http.Request('GET', Uri.parse(restUrl)));

      expect(await response.stream.bytesToString(), other);
      expect(source.rejectionRefreshes, 0);
    });

    test('a streamed request cannot be copied, so it keeps the 401', () async {
      final wire = _ScriptedClient([(401, _jwtExpired)]);
      final source = _FakeTokenSource.signedInAs('user-a')
        ..afterRejection = (accessToken: 'newer', userId: 'user-a');
      final client = AuthRefreshingClient(
        wire,
        anonKey: anonKey,
        tokenSource: source,
      );

      final streamed = http.StreamedRequest('POST', Uri.parse(restUrl));
      unawaited(streamed.sink.close());
      final response = await client.send(streamed);

      expect(response.statusCode, 401);
      expect(source.rejectionRefreshes, 0);
    });
  });
}
