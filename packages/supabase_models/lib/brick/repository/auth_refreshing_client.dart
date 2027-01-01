import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:logging/logging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../http/timeout_http_client.dart';

/// Establishes a fresh Supabase session (refresh, or full sign-in from
/// whatever credentials the app has on hand) and returns an access token, or
/// `null` if none could be obtained. Kept as an injected function rather than
/// a direct dependency so this file — the shared transport every Supabase
/// call routes through — doesn't have to import the app's login/service
/// layer; see `Repository` for the production wiring
/// (`SupabaseSessionService.ensureAccessToken`).
typedef EnsureAccessToken = Future<String?> Function();

/// Header carrying the `auth.uid()` that was signed in when a request was
/// first enqueued.
///
/// Brick's offline queue serializes a request's headers into SQLite, so this
/// rides along with the job and survives an app restart. It is stripped by
/// [AuthRefreshingClient] before the request leaves the device — Supabase
/// never sees it. This mirrors Brick's own `X-Brick-OfflineFirstPolicy`.
const String enqueuedUserHeader = 'X-Flipper-Enqueued-Uid';

/// Ownership stamp for a write created while no one was signed in.
///
/// Never equal to a real `auth.uid()`, so [AuthRefreshingClient] discards such
/// a job instead of committing it under whoever signs in next. A missing stamp
/// therefore means exactly one thing — a row queued before uid tagging existed.
const String signedOutEnqueuedUser = 'signed-out';

/// A live access token together with the user it belongs to.
typedef QueuedAuth = ({String accessToken, String userId});

/// Supplies a non-expired access token for outgoing requests.
///
/// Exists as a seam so the queue clients can be tested without a live
/// Supabase session.
abstract class AccessTokenSource {
  /// Returns a usable token, refreshing if necessary, or `null` when there is
  /// no session to authenticate with.
  Future<QueuedAuth?> current();

  /// The signed-in user, without triggering a refresh. `null` when signed out.
  String? get currentUserId;

  /// A token fresh from the auth server after PostgREST rejected
  /// [rejectedToken] ("JWT expired"), or `null` if none could be had.
  ///
  /// [current] trusts the device clock. A till whose clock runs behind thinks
  /// a dead token is still good, so this skips that check and refreshes.
  Future<QueuedAuth?> refreshAfterRejection(String rejectedToken);
}

/// [AccessTokenSource] backed by the ambient `Supabase.instance` session.
///
/// When there is no session at all — not just an expiring one — this falls
/// through to the injected [EnsureAccessToken] (production wiring:
/// `SupabaseSessionService.ensureAccessToken`), which refreshes or, failing
/// that, signs back in from the phone/email stored at login. That keeps
/// sign-in logic in exactly one place: every Supabase call goes through
/// [Supabase.instance.client], which is wired to route through this class
/// (see `Repository`'s `httpClient:`), so no other call site — present or
/// future — can independently forget to establish a session before reading.
///
/// Without an injected [EnsureAccessToken] (e.g. in tests), this only retries
/// `auth.refreshSession()` — it never signs in from scratch.
class SupabaseAccessTokenSource implements AccessTokenSource {
  /// Refresh this long before the token actually expires, so a request that is
  /// in flight when the clock rolls over is not rejected.
  static const Duration _expiryLeeway = Duration(minutes: 1);

  /// After a failed refresh/sign-in, don't try again for this long. The queue
  /// ticks every 5 seconds; without a cooldown a broken session would hammer
  /// `/auth/v1/token`.
  static const Duration _refreshCooldown = Duration(seconds: 30);

  final Logger _logger;
  final EnsureAccessToken? _ensureAccessToken;

  /// Deduplicates concurrent establish attempts; the queue and an ad-hoc read
  /// (e.g. `isBranchEnableForPayment`) can both trip this at the same moment.
  Future<QueuedAuth?>? _inFlightEstablish;
  DateTime? _refreshFailedAt;

  SupabaseAccessTokenSource({
    Logger? logger,
    EnsureAccessToken? ensureAccessToken,
  })  : _logger = logger ?? Logger('SupabaseAccessTokenSource'),
        _ensureAccessToken = ensureAccessToken;

  @override
  String? get currentUserId => _auth?.currentSession?.user.id;

  @override
  Future<QueuedAuth?> current() async {
    final auth = _auth;
    if (auth == null) return null;

    final session = auth.currentSession;
    if (session != null && !_isExpiring(session)) return _asAuth(session);

    final failedAt = _refreshFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _refreshCooldown) {
      return null;
    }

    return _inFlightEstablish ??= _establishSession(auth);
  }

  /// `null` until `Supabase.initialize` has completed.
  GoTrueClient? get _auth {
    try {
      return Supabase.instance.client.auth;
    } catch (_) {
      return null;
    }
  }

  QueuedAuth _asAuth(Session session) =>
      (accessToken: session.accessToken, userId: session.user.id);

  Future<QueuedAuth?> _establishSession(GoTrueClient auth) async {
    // The session object, not its token string: a refresh in the same second
    // can return a byte-identical JWT, but always installs a new Session.
    final before = auth.currentSession;
    try {
      final ensure = _ensureAccessToken;
      final token = ensure != null
          ? await ensure()
          : (await auth.refreshSession()).session?.accessToken;

      final session = _auth?.currentSession;
      final userId = session?.user.id;
      // The cached token handed straight back, already expiring, is no token:
      // sending it only earns a "JWT expired" rejection. A session the call
      // replaced was just issued by the server and is kept even if the device
      // clock (running ahead) calls it expired.
      final stale = session != null &&
          identical(session, before) &&
          session.accessToken == token &&
          _isExpiring(session);
      if (token == null || token.isEmpty || userId == null || stale) {
        _refreshFailedAt = DateTime.now();
        return null;
      }
      _refreshFailedAt = null;
      return (accessToken: token, userId: userId);
    } catch (e) {
      _refreshFailedAt = DateTime.now();
      _logger.warning('Failed to establish Supabase session: $e');
      return null;
    } finally {
      _inFlightEstablish = null;
    }
  }

  @override
  Future<QueuedAuth?> refreshAfterRejection(String rejectedToken) async {
    final auth = _auth;
    if (auth == null) return null;

    // Another request already refreshed: use its token, don't rotate again.
    final session = auth.currentSession;
    if (session != null &&
        session.accessToken.isNotEmpty &&
        session.accessToken != rejectedToken) {
      return _asAuth(session);
    }

    final failedAt = _refreshFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _refreshCooldown) {
      return null;
    }

    // Requests rejected at once need no guard of their own: gotrue merges
    // concurrent refreshes of the same refresh token into one call.
    try {
      final refreshed = (await auth.refreshSession()).session;
      if (refreshed != null && refreshed.accessToken.isNotEmpty) {
        _refreshFailedAt = null;
        return _asAuth(refreshed);
      }
    } catch (e) {
      _logger.warning('Refresh after a rejected token failed: $e');
    }
    _refreshFailedAt = DateTime.now();
    return null;
  }

  bool _isExpiring(Session session) {
    final expiresAt = session.expiresAt;
    if (expiresAt == null) return session.isExpired;

    final expiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
    return DateTime.now().add(_expiryLeeway).isAfter(expiry);
  }
}

/// PostgREST. Only these get the unreachable reply and the expired-token
/// resend; Storage and Functions keep their own error handling.
const _restPath = '/rest/v1';

/// Code of the reply [AuthRefreshingClient] gives when a PostgREST call never
/// got an answer (no network, timeout, TLS failure). Before it existed, Brick's
/// offline queue turned these into an anonymous `501 unknown internal error`.
const String supabaseUnreachableCode = 'FLIPPER_UNREACHABLE';

/// Paths whose requests are authenticated with the user's access token.
const _authenticatedPaths = ['/rest/v1', '/storage/v1', '/functions/v1'];

/// Paths that carry their own credentials and must be forwarded untouched.
/// Rewriting the header on the token endpoint would break session refresh
/// (and recurse, since refreshes are issued through the same client).
const _passthroughPaths = ['/auth/v1'];

bool _isAuthenticatedPath(String path) =>
    !_passthroughPaths.any(path.startsWith) &&
    _authenticatedPaths.any(path.startsWith);

/// Tags outgoing writes with the `auth.uid()` that owns them.
///
/// This must sit **above** Brick's offline queue: the queue serializes headers
/// when the job is written to SQLite, before [AuthRefreshingClient] ever runs,
/// so a stamp applied lower down would not be persisted with the job.
class EnqueuedUserStampClient extends http.BaseClient {
  static const _pushMethods = ['POST', 'PUT', 'PATCH', 'DELETE'];

  final http.Client _inner;
  final AccessTokenSource _tokenSource;

  EnqueuedUserStampClient(this._inner, {AccessTokenSource? tokenSource})
      : _tokenSource = tokenSource ?? SupabaseAccessTokenSource();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_pushMethods.contains(request.method) &&
        _isAuthenticatedPath(request.url.path)) {
      // Stamp unconditionally. Leaving a signed-out write unstamped would make
      // it indistinguishable from a legacy job, and legacy jobs are replayed
      // as-is — so the next user to sign in would commit it as their own.
      request.headers[enqueuedUserHeader] =
          _tokenSource.currentUserId ?? signedOutEnqueuedUser;
    }

    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

/// An [http.Client] that stamps a *current* Supabase access token onto every
/// outgoing PostgREST/Storage/Functions request.
///
/// This sits **below** Brick's offline queue. That matters: the queue
/// serializes a request's entire header map into SQLite when the request is
/// created (`RestRequestSqliteCache.toSqlite`) and replays it verbatim later,
/// so a job that waits longer than the access-token lifetime (1h by default)
/// would otherwise be sent with a dead JWT and rejected by PostgREST with a
/// 401. Because this client runs on both the first attempt and every replay,
/// the stored `Authorization` header is always overwritten with a live one.
///
/// Two cases are not sent at all:
///
/// * No session — synthesizes a retryable [_noSessionStatus] so the job stays
///   queued rather than burning an unauthenticated round trip.
/// * The job was enqueued by a *different* user (see [enqueuedUserHeader]) —
///   synthesizes [_wrongUserStatus], which is outside the queue's reattempt
///   list, so the job is dropped. Without this, a write parked by user A would
///   be committed under user B's identity after a handover on a shared device,
///   which no RLS policy can catch because the credentials really are B's.
///
/// Every request it sends has [TimeoutHttpClient]'s time limit (60 seconds by
/// default, 5 minutes for Storage uploads). A server that never answers would
/// otherwise hang the caller and block the serial offline queue.
class AuthRefreshingClient extends http.BaseClient {
  /// Retryable status used when there is no session to authenticate with.
  /// Must be present in the queue's `reattemptForStatusCodes`.
  static const int _noSessionStatus = 503;

  /// Terminal status used when a job belongs to a different user. Must be
  /// absent from `reattemptForStatusCodes` so the job is discarded.
  static const int _wrongUserStatus = 403;

  final http.Client _inner;
  final String _anonKey;
  final AccessTokenSource _tokenSource;
  final Logger _logger;

  AuthRefreshingClient(
    http.Client inner, {
    required String anonKey,
    AccessTokenSource? tokenSource,
    Logger? logger,
    Duration requestTimeout = TimeoutHttpClient.defaultTimeout,
  })  : _inner = TimeoutHttpClient(inner, timeout: requestTimeout),
        _anonKey = anonKey,
        _logger = logger ?? Logger('AuthRefreshingClient'),
        _tokenSource = tokenSource ?? SupabaseAccessTokenSource();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (!_isAuthenticatedPath(path)) return _inner.send(request);

    final auth = await _tokenSource.current();

    if (auth == null) {
      _logger.warning(
        'No Supabase session; holding ${request.method} $path in the queue',
      );
      return _refuse(
        request,
        status: _noSessionStatus,
        code: 'no_session',
        message: 'No active Supabase session',
      );
    }

    // Strip before forwarding — this header is for us, not for Supabase.
    final enqueuedBy = request.headers.remove(enqueuedUserHeader);

    // Absent on jobs queued before uid tagging existed; those are sent as-is
    // rather than discarded.
    if (enqueuedBy != null && enqueuedBy != auth.userId) {
      _logger.warning(
        'Dropping ${request.method} $path: queued by $enqueuedBy but the '
        'active session is ${auth.userId}',
      );
      return _refuse(
        request,
        status: _wrongUserStatus,
        code: 'enqueued_by_other_user',
        message: 'Queued request belongs to a different user',
      );
    }

    // Overwrite rather than add: a replayed request already carries a stale
    // Authorization header from whenever it was first queued.
    request.headers['Authorization'] = 'Bearer ${auth.accessToken}';
    request.headers['apikey'] = _anonKey;

    if (!path.startsWith(_restPath)) return _inner.send(request);

    final response = await _sendOrUnreachable(request);
    return _resendIfJwtExpired(request, response, auth);
  }

  /// Sends [request], turning a transport failure into a retryable
  /// [supabaseUnreachableCode] reply that names the method and table.
  ///
  /// 503 is in the offline queue's reattempt list, so a queued write stays
  /// queued exactly as it did when the exception reached the queue. Callers
  /// still get a PostgrestException, now one that says what failed. Only the
  /// path goes in the message: query strings can carry customer values.
  Future<http.StreamedResponse> _sendOrUnreachable(
    http.BaseRequest request,
  ) async {
    try {
      return await _inner.send(request);
    } on Exception catch (e) {
      _logger.warning(
        'Could not reach Supabase for ${request.method} ${request.url.path}: '
        '${e.runtimeType}',
      );
      return _refuse(
        request,
        status: _noSessionStatus,
        code: supabaseUnreachableCode,
        message: 'Could not reach server (${e.runtimeType}) for '
            '${request.method} ${request.url.path}',
      );
    }
  }

  /// When PostgREST answers "JWT expired" (PGRST303), refreshes the session
  /// and sends the request once more with the new token.
  ///
  /// Safe to repeat: PostgREST rejects the token before running anything.
  /// Only an [http.Request] can be copied; anything else keeps the 401.
  Future<http.StreamedResponse> _resendIfJwtExpired(
    http.BaseRequest request,
    http.StreamedResponse response,
    QueuedAuth sentWith,
  ) async {
    if (response.statusCode != 401 || request is! http.Request) {
      return response;
    }
    final bytes = await response.stream.toBytes();
    final rejected = http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: request,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
    );
    if (!_isJwtExpired(bytes)) return rejected;

    final fresh =
        await _tokenSource.refreshAfterRejection(sentWith.accessToken);
    // The ownership check above was made for this user. If someone else
    // signed in meanwhile, resending would commit this write as theirs, so
    // the job is dropped exactly as a job queued by another user is.
    if (fresh != null && fresh.userId != sentWith.userId) {
      _logger.warning(
        'Not resending ${request.method} ${request.url.path}: the session now '
        'belongs to another user',
      );
      return _refuse(
        request,
        status: _wrongUserStatus,
        code: 'enqueued_by_other_user',
        message: 'Queued request belongs to a different user',
      );
    }

    final http.StreamedResponse resent;
    if (fresh == null) {
      resent = rejected;
    } else {
      final retry = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..bodyBytes = request.bodyBytes;
      retry.headers['Authorization'] = 'Bearer ${fresh.accessToken}';
      _logger.info(
        'Resending ${request.method} ${request.url.path} after JWT expired',
      );
      final answer = await _sendOrUnreachable(retry);
      if (answer.statusCode != 401) return answer;
      final bytes = await answer.stream.toBytes();
      resent = http.StreamedResponse(
        Stream.value(bytes),
        answer.statusCode,
        contentLength: bytes.length,
        request: retry,
        headers: answer.headers,
        reasonPhrase: answer.reasonPhrase,
      );
      // A different 401 (a real permission error) is the server's answer.
      if (!_isJwtExpired(bytes)) return resent;
    }

    // Still no token PostgREST accepts (the refresh failed, is cooling down,
    // or the new token was refused too). A bare 401 is outside the offline
    // queue's reattempt list, so the queue would delete a write the server
    // never saw; a retryable reply keeps it queued until a token can be had.
    await resent.stream.drain<void>();
    return _refuse(
      request,
      status: _noSessionStatus,
      code: 'jwt_expired',
      message: 'JWT expired and no fresh token yet',
    );
  }

  static bool _isJwtExpired(List<int> body) =>
      utf8.decode(body, allowMalformed: true).contains('PGRST303');

  /// Builds a locally-synthesized response shaped like a PostgREST error, so
  /// postgrest_dart raises a normal PostgrestException rather than choking on
  /// an unparseable body.
  http.StreamedResponse _refuse(
    http.BaseRequest request, {
    required int status,
    required String code,
    required String message,
  }) {
    final body = jsonEncode({
      'code': code,
      'message': message,
      'details': null,
      'hint': null,
    });

    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: request,
      contentLength: body.length,
      headers: const {'content-type': 'application/json; charset=utf-8'},
      reasonPhrase: message,
    );
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}
