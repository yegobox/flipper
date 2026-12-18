import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/secrets.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/supabase_session_service.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_models/brick/repository/storage.dart';

/// Bearer tokens for the data-connector HTTP API.
///
/// Shaped after [SupabaseSessionService]: one `ensureAccessToken()` that hands
/// back a usable token or null, and an `authHeaders()` for callers that just
/// want a header map.
///
/// Two things here are load-bearing and easy to get wrong:
///
/// **Refresh is single-flight.** Access tokens last 15 minutes and a POS
/// screen fires several requests at once, so N callers would otherwise each
/// refresh. Refresh tokens rotate, so the losers of that race would present a
/// token the server has already retired — which the server reads as theft and
/// answers by revoking the whole device. One shared future avoids that
/// entirely.
///
/// **Failure is soft.** This runs tills in real shops. Every path that cannot
/// produce a token returns null so the caller sends an unauthenticated
/// request, which still succeeds while the server is in warn mode and
/// degrades only that feature once it is enforcing. Selling does not go
/// through this service at all — it goes through Ditto — so an auth outage
/// must never stop a sale.
class DataConnectorSessionService {
  DataConnectorSessionService._();

  static const _deviceIdKey = 'dataConnectorDeviceId';
  static const _accessTokenKey = 'dataConnectorAccessToken';
  static const _accessExpiryKey = 'dataConnectorAccessExpiresAt';
  static const _refreshTokenKey = 'dataConnectorRefreshToken';

  /// Install id minted here when the app has no `thisDeviceId` (every phone).
  /// Survives logout and [reset], like `thisDeviceId`. See [_installId].
  static const _installIdKey = 'dataConnectorInstallId';

  /// Treat a token as stale this long before it actually expires, so a request
  /// in flight does not expire mid-journey. Matches `SupabaseSessionService`.
  static const _skew = Duration(minutes: 2);

  static const _timeout = Duration(seconds: 20);

  /// Joins concurrent callers onto one refresh. See the class comment.
  static Future<String?>? _inFlight;

  /// Bumped by [reset]. An attempt that started before the reset must not
  /// write its result afterwards: on a branch switch that would persist a
  /// token carrying the *old* branch's claims, and every later call would
  /// read it back out of storage and ask the server for the wrong tenant.
  static int _generation = 0;

  /// Lets tests inject a client without a DI container.
  static http.Client? testClient;

  static http.Client get _client => testClient ?? http.Client();

  /// The bits of app state this service needs.
  ///
  /// Injectable so the token lifecycle can be tested without booting the
  /// locator, and so `ProxyService` is reached for in exactly one place
  /// instead of scattered through every read and write.
  static DataConnectorSessionEnv env = const ProxyServiceSessionEnv();

  /// Forgets the cached session. Call on logout and on branch switch: the
  /// token carries branch and business claims, so a stale one would ask the
  /// server for the wrong tenant.
  ///
  /// Abandoning an in-flight attempt is safe here precisely because this also
  /// erases the refresh token: a caller that starts over goes to `_enroll`,
  /// so no refresh token is ever presented twice.
  static Future<void> reset() async {
    _generation++;
    _inFlight = null;
    await _clearStoredCredentials();
  }

  static Future<void> _clearStoredCredentials() async {
    await env.write(_accessTokenKey, '');
    await env.write(_accessExpiryKey, '');
    await env.write(_refreshTokenKey, '');
  }

  /// Drops only the access token, keeping the refresh token.
  ///
  /// This is the 401 path: the access token was rejected, but the refresh
  /// token is probably still good, so the next call should refresh rather
  /// than re-enrol.
  ///
  /// A refresh already running makes this a no-op. Clearing the cached token
  /// under it would be pointless — the attempt is about to overwrite it — and
  /// dropping `_inFlight` would be actively harmful: the next caller would
  /// start a second refresh with the same refresh token, the server would see
  /// a retired token replayed, and it would revoke the device. That is the
  /// exact race the single-flight future exists to prevent, and a 401 on a
  /// parallel request is the ordinary way to hit it.
  static Future<void> invalidateAccessToken() async {
    if (_inFlight != null) return;
    await env.write(_accessTokenKey, '');
    await env.write(_accessExpiryKey, '');
  }

  static String? _nonEmpty(String key) {
    final v = env.read(key);
    if (v == null || v.trim().isEmpty) return null;
    return v.trim();
  }

  /// Whether a token expiring at [expiresAtEpochMs] is still usable at [now].
  ///
  /// Pure and public so the skew behaviour can be tested without a preference
  /// store, a signed-in user or a clock. An unparseable or missing expiry is
  /// treated as stale: refreshing needlessly is cheap, using a dead token is
  /// a failed request.
  @visibleForTesting
  static bool isAccessTokenFresh({
    required String? expiresAtEpochMs,
    required DateTime now,
    Duration skew = _skew,
  }) {
    if (expiresAtEpochMs == null) return false;
    final epochMs = int.tryParse(expiresAtEpochMs);
    if (epochMs == null) return false;
    final expiry = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return now.isBefore(expiry.subtract(skew));
  }

  static bool _accessTokenLooksValid() {
    if (_nonEmpty(_accessTokenKey) == null) return false;
    return isAccessTokenFresh(
      expiresAtEpochMs: _nonEmpty(_accessExpiryKey),
      now: DateTime.now(),
    );
  }

  /// A usable access token, or null when one cannot be obtained.
  ///
  /// [baseUrl] is the resolved data-connector base (per-branch, from
  /// `Ebm.dataConnectorUrl`), so this follows the same host the request will.
  static Future<String?> ensureAccessToken({required String baseUrl}) async {
    final rebind = _needsBranchRebind();
    if (!rebind && _accessTokenLooksValid()) {
      return _nonEmpty(_accessTokenKey);
    }
    // Join an in-progress refresh rather than starting a second one.
    final existing = _inFlight;
    if (existing != null) return existing;

    final attempt = rebind
        ? _rebindToBranch(baseUrl: baseUrl, generation: _generation)
        : _refreshOrEnroll(baseUrl: baseUrl, generation: _generation);
    _inFlight = attempt;
    try {
      return await attempt;
    } finally {
      // Only retract our own attempt. A `reset()` part-way through this one
      // has already installed null (or a newer attempt), and clearing
      // unconditionally would retract that instead.
      if (identical(_inFlight, attempt)) _inFlight = null;
    }
  }

  /// `Authorization` header, or an empty map when unauthenticated.
  ///
  /// Empty rather than throwing: callers merge this into their headers and
  /// must keep working during the warn-mode rollout.
  static Future<Map<String, String>> authHeaders({
    required String baseUrl,
  }) async {
    final token = await ensureAccessToken(baseUrl: baseUrl);
    if (token == null) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  static Future<String?> _refreshOrEnroll({
    required String baseUrl,
    required int generation,
  }) async {
    final refreshToken = _nonEmpty(_refreshTokenKey);
    if (refreshToken != null) {
      final result = await _refresh(
        baseUrl: baseUrl,
        refreshToken: refreshToken,
        generation: generation,
      );
      if (result.token != null) return result.token;
      // A reset landed while we were waiting. Its clear already ran, so
      // clearing again here could wipe a newer attempt's credentials.
      if (generation != _generation) return null;
      if (!result.rejected) {
        // We never reached the server, so we know nothing about the token.
        // Keeping it is the whole point: re-enrolling needs a signed-in
        // Firebase user, which an offline device may not be able to prove,
        // so discarding a good token over a dropped connection could strand
        // the device until the next login.
        return null;
      }
      // The refresh token is dead — expired, revoked, or retired by a
      // rotation this device lost. Re-enrolling is the recovery path; logging
      // the user out over it would be wildly disproportionate.
      talker.warning('data-connector: refresh failed, re-enrolling');
      await _clearStoredCredentials();
      if (generation != _generation) return null;
    }
    return _enroll(baseUrl: baseUrl, generation: generation);
  }

  /// The branch a re-enrolment was last tried for in this run. Keeps a till
  /// whose enrolment keeps failing from trying again on every request.
  static String? _rebindTriedFor;

  /// Set by [_enroll] once it actually sends a request. Its early returns
  /// (no user id, identity or install id yet, all normal during boot) send
  /// nothing, and must not use up the one re-enrolment a branch gets.
  static bool _enrollSent = false;

  @visibleForTesting
  static void forgetRebindAttempt() => _rebindTriedFor = null;

  /// Whether the stored session was enrolled before this till had a branch.
  ///
  /// The connector binds a device to the branch sent at enrolment, and every
  /// refresh keeps that binding. A till that enrolled right after login,
  /// before a branch was chosen, therefore carried no branch for good, and
  /// the connector refused it everything that needs one (receipt uploads
  /// among them) with "this device is not bound to a branch; re-enrol".
  static bool _needsBranchRebind() {
    final branch = env.branchId?.trim();
    if (branch == null || branch.isEmpty || _rebindTriedFor == branch) {
      return false;
    }
    final token = _nonEmpty(_accessTokenKey);
    // No session yet: the enrolment that makes one sends the branch.
    if (token == null) return false;
    return branchClaimOf(token) == '';
  }

  /// The branch claim (`brid`) of an access token: `''` when the token
  /// carries none, null when it cannot be read as a JWT at all.
  @visibleForTesting
  static String? branchClaimOf(String jwt) {
    final parts = jwt.split('.');
    if (parts.length != 3) return null;
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      final claims = jsonDecode(payload);
      if (claims is! Map) return null;
      final brid = claims['brid'];
      return brid is String ? brid.trim() : '';
    } catch (_) {
      return null;
    }
  }

  /// Enrols again so the device is bound to the branch it now has.
  ///
  /// The old session is kept until the new one is stored: a till that cannot
  /// enrol right now (offline, no signed-in user) carries on exactly as
  /// before rather than losing the token it has.
  static Future<String?> _rebindToBranch({
    required String baseUrl,
    required int generation,
  }) async {
    final branch = env.branchId?.trim();
    // Latched before the await so concurrent callers don't all enrol.
    _rebindTriedFor = branch;
    talker.info(
      'data-connector: session has no branch, enrolling again for '
      'branch=${env.branchId}',
    );
    _enrollSent = false;
    final token = await _enroll(baseUrl: baseUrl, generation: generation);
    // Nothing reached the server (boot, no user or session yet): let the
    // next call try again instead of leaving the till unbound until restart.
    if (!_enrollSent && _rebindTriedFor == branch) _rebindTriedFor = null;
    if (token != null) return token;
    if (generation != _generation) return null;
    if (_accessTokenLooksValid()) return _nonEmpty(_accessTokenKey);
    return _refreshOrEnroll(baseUrl: baseUrl, generation: generation);
  }

  static Uri _endpoint(String baseUrl, String path) {
    final normalized = baseUrl.endsWith('/') ? baseUrl : '$baseUrl/';
    return Uri.parse('$normalized$path');
  }

  static Future<_RefreshResult> _refresh({
    required String baseUrl,
    required String refreshToken,
    required int generation,
  }) async {
    try {
      final response = await _client
          .post(
            _endpoint(baseUrl, 'auth/token'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        if (!_refusesToken(response.statusCode)) {
          // A 5xx is the connector or its Supabase store failing, not a
          // verdict on the token. Treating it as one wiped the token on every
          // restart, and re-enrolment fails against the same outage, so the
          // phone was left with no token at all.
          talker.warning(
            'data-connector: refresh failed (${response.statusCode}), '
            'keeping the refresh token',
          );
          return const _RefreshResult.unreachable();
        }
        talker.warning(
          'data-connector: refresh rejected (${response.statusCode})',
        );
        return const _RefreshResult.rejected();
      }
      final token = await _persist(response.body, generation);
      // A 200 we cannot parse is still the server refusing to renew us, so
      // treat it as a rejection rather than retrying against a token the
      // server has already rotated away.
      if (token == null) return const _RefreshResult.rejected();
      return _RefreshResult.renewed(token);
    } catch (e) {
      // Offline, DNS failure, connector down. Not an auth problem; do not
      // discard the refresh token over it.
      talker.warning('data-connector: refresh errored: $e');
      return const _RefreshResult.unreachable();
    }
  }

  /// Whether a non-200 from `/auth/token` means the token itself is dead.
  ///
  /// The connector refuses a token with 401 and a malformed request with
  /// 400/422. Anything else — 5xx, a 404 or 502 from the proxy, 408, 429 —
  /// says nothing about the token.
  static bool _refusesToken(int status) =>
      status == 400 || status == 401 || status == 403 || status == 422;

  static Future<String?> _enroll({
    required String baseUrl,
    required int generation,
  }) async {
    // Session setup writes the Flipper user id after sign-in, and until it
    // does the connector can only refuse a Firebase enrolment ("send userId
    // to link it"). Nothing is cached on this path, so the next call after
    // the id lands enrols normally.
    final userId = env.userId;
    if (userId == null || userId.trim().isEmpty) {
      talker.warning(
        'data-connector: no Flipper user id yet, deferring enrolment',
      );
      return null;
    }

    final identity = await env.identityProof();
    if (identity == null) {
      // Normal during boot, but indistinguishable from a real failure unless
      // it says so: a silent null here looks exactly like a rejected
      // enrolment from outside, which is what made this hard to place.
      talker.warning(
        'data-connector: no Firebase user and no Supabase session, '
        'skipping enrolment (requests go out unauthenticated)',
      );
      return null;
    }

    final installId = await _installId();
    if (installId == null) {
      talker.warning('data-connector: no install id, cannot enrol');
      return null;
    }

    talker.info(
      'data-connector: enrolling device=$installId user=$userId '
      'business=${env.businessId} branch=${env.branchId}',
    );

    _enrollSent = true;
    try {
      final response = await _client
          .post(
            _endpoint(baseUrl, 'auth/enroll'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'enrollKey': AppSecrets.dataConnectorEnrollKey,
              'installId': installId,
              ...identity,
              // The connector cannot derive this from a Firebase token:
              // `users` is keyed by Flipper's own uuid and no row carries a
              // Firebase uid yet. Sending it lets the server link the two on
              // first use, and check it against the binding thereafter.
              'userId': userId,
              'businessId': env.businessId,
              'branchId': env.branchId,
              'platform': _platformLabel(),
            }),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) {
        // The body carries which check failed -- identity mismatch, branch
        // access, enrol key -- and without it the status alone says nothing.
        talker.warning(
          'data-connector: enrolment rejected (${response.statusCode}) '
          '${response.body}',
        );
        return null;
      }
      final token = await _persist(response.body, generation);
      if (token != null) talker.info('data-connector: device enrolled');
      return token;
    } catch (e) {
      talker.warning('data-connector: enrolment errored: $e');
      return null;
    }
  }

  /// Stable per-install id.
  ///
  /// Never the server-assigned device id: the connector keys its device row
  /// on (installId, userId), so sending the device id back after the first
  /// enrolment would change the key and create a second row every time.
  ///
  /// `thisDeviceId` is only ever written on desktop (it is the id of the
  /// desktop's `Device` row), so on Android and iOS it is always null.
  /// Relying on it alone meant phones never enrolled, sent every request
  /// unauthenticated, and got 401 on every connector feature the moment the
  /// server started enforcing. When it is missing we mint our own id once and
  /// keep it.
  ///
  /// A minted id wins over a `thisDeviceId` that appears later — a desktop
  /// that enrolled before its device row was saved — so the key the server
  /// has does not change under it.
  static Future<String?> _installId() async {
    final minted = _nonEmpty(_installIdKey);
    if (minted != null) return minted;

    final existing = env.installId;
    if (existing != null && existing.trim().isNotEmpty) return existing.trim();

    await env.write(_installIdKey, _newInstallId());
    // Read back rather than trusting the write: the preference box drops
    // writes to keys missing from its allowlist without saying so, and an id
    // that does not persist would mint a new device row on every enrolment.
    return _nonEmpty(_installIdKey);
  }

  /// A random v4 UUID. Not a secret, just unique per install.
  static String _newInstallId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static String _platformLabel() => env.read('defaultApp') ?? 'flipper';

  /// Stores a token response and returns the access token.
  ///
  /// The refresh token is written BEFORE this returns. The server has already
  /// retired the previous one, so losing the new one to a crash here would
  /// strand the device — recoverable only by re-enrolment.
  ///
  /// [generation] is the value [_generation] held when this attempt started.
  /// `env.write` is asynchronous, so a [reset] can land between any two of
  /// the writes below; re-checking after each one keeps a half-written
  /// old-branch session from outliving the switch. On a mismatch we clear
  /// whatever we already wrote rather than leaving a partial session behind.
  static Future<String?> _persist(String responseBody, int generation) async {
    try {
      final decoded = jsonDecode(responseBody);
      if (decoded is! Map) return null;

      final access = decoded['accessToken'];
      final refresh = decoded['refreshToken'];
      final expiresIn = decoded['expiresIn'];
      if (access is! String || access.isEmpty) return null;

      if (generation != _generation) return null;

      if (refresh is String && refresh.isNotEmpty) {
        await env.write(_refreshTokenKey, refresh);
        if (generation != _generation) return await _abandon();
      }
      final deviceId = decoded['deviceId'];
      if (deviceId is String && deviceId.isNotEmpty) {
        // Not cleared by `_abandon`: the device id identifies the install,
        // not the session, and survives reset by design.
        await env.write(_deviceIdKey, deviceId);
        if (generation != _generation) return await _abandon();
      }

      final ttlSeconds = expiresIn is int
          ? expiresIn
          : int.tryParse('${expiresIn ?? ''}') ?? 900;
      final expiresAt = DateTime.now()
          .add(Duration(seconds: ttlSeconds))
          .millisecondsSinceEpoch;

      await env.write(_accessTokenKey, access);
      if (generation != _generation) return await _abandon();
      await env.write(_accessExpiryKey, '$expiresAt');
      if (generation != _generation) return await _abandon();
      return access;
    } catch (e) {
      talker.warning('data-connector: could not parse token response: $e');
      return null;
    }
  }

  /// A reset overtook this attempt. Undo the partial write and hand the
  /// caller nothing, so it falls back to an unauthenticated request rather
  /// than one carrying the previous tenant's claims.
  static Future<String?> _abandon() async {
    talker.warning('data-connector: session reset mid-attempt, discarding');
    await _clearStoredCredentials();
    return null;
  }
}

/// The app state [DataConnectorSessionService] depends on.
///
/// Exists so the service can be driven in a test without a service locator,
/// a preference file or a signed-in Firebase user.
abstract interface class DataConnectorSessionEnv {
  String? read(String key);

  Future<void> write(String key, String value);

  /// Stable id for this install, surviving logout.
  String? get installId;

  String? get businessId;

  String? get branchId;

  /// Flipper's own user id (`users.id`), not the Firebase uid.
  String? get userId;

  /// Proof of identity for enrolment, or null when nobody is signed in.
  Future<Map<String, String>?> identityProof();
}

/// The production implementation: preferences via the service locator's
/// preference box, identity via Firebase.
class ProxyServiceSessionEnv implements DataConnectorSessionEnv {
  const ProxyServiceSessionEnv();

  /// The one place this reaches for the locator.
  LocalStorage get _box => ProxyService.box;

  @override
  String? read(String key) => _box.readString(key: key);

  @override
  Future<void> write(String key, String value) =>
      _box.writeString(key: key, value: value);

  /// Reuses `thisDeviceId`, which is deliberately excluded from the session
  /// keys cleared at logout, so re-enrolling reuses one device row rather
  /// than creating one per login.
  @override
  String? get installId => _box.getThisDeviceId();

  @override
  String? get userId => _box.getUserId()?.toString();

  @override
  String? get businessId => _box.getBusinessId()?.toString();

  @override
  String? get branchId => _box.getBranchId()?.toString();

  /// Firebase first, Supabase second.
  ///
  /// The POS app does not reliably have a Firebase user — on desktop
  /// `FirebaseAuth.currentUser` is routinely null, which silently skipped
  /// enrolment entirely and left every request unauthenticated. It always has
  /// a Supabase session though, because that is what the rest of the app
  /// signs in with, and the connector can resolve a Flipper user from the
  /// verified email on it.
  @override
  Future<Map<String, String>?> identityProof() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      final idToken = await user?.getIdToken();
      if (idToken != null && idToken.isNotEmpty) {
        return {'firebaseIdToken': idToken};
      }
    } catch (e) {
      talker.warning('data-connector: could not read Firebase ID token: $e');
    }

    try {
      final supabaseToken = await SupabaseSessionService.ensureAccessToken();
      if (supabaseToken != null && supabaseToken.isNotEmpty) {
        talker.info('data-connector: enrolling with the Supabase session');
        return {'supabaseAccessToken': supabaseToken};
      }
    } catch (e) {
      talker.warning('data-connector: could not read Supabase session: $e');
    }

    return null;
  }
}

/// The outcome of one refresh attempt.
///
/// A bare `String?` conflated two cases that call for opposite responses: the
/// server saying "this token is dead" (re-enrol) and the network saying
/// nothing at all (keep the token and try later). Collapsing them meant every
/// offline blip burned the refresh token.
class _RefreshResult {
  const _RefreshResult.renewed(String this.token) : rejected = false;

  /// The server answered, and the answer was no.
  const _RefreshResult.rejected() : token = null, rejected = true;

  /// We never got an answer. Says nothing about the token's validity.
  const _RefreshResult.unreachable() : token = null, rejected = false;

  final String? token;
  final bool rejected;
}
