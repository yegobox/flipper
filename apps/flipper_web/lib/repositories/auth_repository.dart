import 'package:flipper_localize/flipper_localize.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/helperModels/sale_device_id.dart';
import 'package:flipper_models/helpers/otp_destination.dart';
import 'package:flipper_web/core/api_login_key.dart';
import 'package:flipper_web/core/analytics/analytics_provider.dart';
import 'package:flipper_web/core/business_selection_persistence.dart';
import 'package:flipper_web/core/session_persistence.dart';
import 'package:flipper_web/core/user_profile_cache.dart';
import 'package:flipper_web/features/business_selection/business_selection_providers.dart';
import 'package:flipper_web/features/business_selection/session_business_selection.dart';
import 'package:flipper_web/core/utils/http_overrides.dart';
import 'package:flipper_web/core/secrets.dart';
import 'package:flipper_web/core/supabase_provider.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flipper_web/core/ditto/ditto_bootstrap.dart';
import 'package:flipper_web/models/user_profile.dart';
import 'package:flipper_web/repositories/user_repository.dart';

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  final supabase = ref.watch(supabaseProvider);
  final userRepository = ref.watch(userRepositoryProvider);
  return AuthRepository(supabase, userRepository, ref);
});

class AuthRepository {
  final SupabaseClient _supabase;
  final UserRepository _userRepository;
  final Ref _ref;
  late final http.Client _httpClient;

  /// Masked phone or email the last PIN's code went to (`r•••@g•••.com`), from
  /// the server's reply; null when it named neither.
  String? lastOtpDestination;

  AuthRepository(this._supabase, this._userRepository, this._ref) {
    // Ensure HTTP overrides (e.g. badCertificateCallback) are installed
    // before creating the `http.Client` so its underlying HttpClient
    // picks up the overrides on non-web platforms.
    initializeCriticalDependencies();
    _httpClient = http.Client();
  }

  static String? _otpDestinationFrom(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic>
          ? maskOtpDestination(decoded)
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> verifyPin(String pin) async {
    final url = Uri.parse(
      '${kDebugMode ? AppSecrets.apihubDevDomain : AppSecrets.apihubProdDomain}/v2/api/login/pin',
    );

    try {
      final response = await _httpClient
          .post(
            url,
            body: jsonEncode({'pin': pin}),
            headers: {
              'Content-Type': 'application/json',
              'Authorization':
                  'Basic ${base64Encode(utf8.encode('${AppSecrets.publicUsername}:${AppSecrets.publicPassword}'))}',
            },
          )
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        lastOtpDestination = _otpDestinationFrom(response.body);
        unawaited(
          _ref
              .read(productAnalyticsProvider)
              .track(
                'login_pin_submitted',
                properties: const {'source': 'auth_repository'},
              ),
        );
        return true;
      } else if (response.statusCode == 404) {
        unawaited(
          _ref
              .read(productAnalyticsProvider)
              .track(
                AnalyticsEvents.loginFailed,
                properties: const {
                  'source': 'auth_repository',
                  'reason': 'pin_not_found',
                },
              ),
        );
        throw Exception(FlipperL10n.current.webAuthPinNotFound);
      } else if (response.statusCode == 403) {
        unawaited(
          _ref
              .read(productAnalyticsProvider)
              .track(
                AnalyticsEvents.loginFailed,
                properties: const {
                  'source': 'auth_repository',
                  'reason': 'pin_access_denied',
                },
              ),
        );
        throw Exception(FlipperL10n.current.webAuthAccessDenied);
      } else {
        unawaited(
          _ref
              .read(productAnalyticsProvider)
              .track(
                AnalyticsEvents.loginFailed,
                properties: {
                  'source': 'auth_repository',
                  'reason': 'pin_invalid_${response.statusCode}',
                },
              ),
        );
        throw Exception(
          FlipperL10n.current.webAuthInvalidPinCode('${response.statusCode}'),
        );
      }
    } on SocketException catch (e) {
      debugPrint('Socket error: $e');
      throw Exception(FlipperL10n.current.webAuthNetworkFailed);
    } on TimeoutException catch (e) {
      debugPrint('Timeout error: $e');
      throw Exception(FlipperL10n.current.webAuthTimedOut);
    } catch (e) {
      debugPrint('Unexpected error: $e');
      rethrow;
    }
  }

  Future<void> sendOtp() async {
    // This seems to be handled by verifyPin in the existing implementation.
    // If a separate call is needed, it can be added here.
    await Future.delayed(const Duration(seconds: 1));
  }

  Future<bool> verifyOtp(String pin, String otp) async {
    final response = await _httpClient.post(
      Uri.parse(
        '${kDebugMode ? AppSecrets.apihubDevDomain : AppSecrets.apihubProdDomain}/v2/api/login/verify-otp',
      ),
      body: jsonEncode({'pin': pin, 'otp': otp}),
      headers: {
        'Content-Type': 'application/json',
        'Authorization':
            'Basic ${base64Encode(utf8.encode('${AppSecrets.publicUsername}:${AppSecrets.publicPassword}'))}',
      },
    );

    if (response.statusCode == 200) {
      final responseData = jsonDecode(response.body) as Map<String, dynamic>;
      return _completeOtpLogin(responseData);
    } else if (response.statusCode == 404) {
      throw Exception(FlipperL10n.current.webAuthOtpNotFound);
    } else {
      throw Exception(FlipperL10n.current.webAuthInvalidOtp);
    }
  }

  Future<bool> verifyTotp(String pin, String totp) async {
    final response = await _httpClient.post(
      Uri.parse(
        '${kDebugMode ? AppSecrets.apihubDevDomain : AppSecrets.apihubProdDomain}/v2/api/login/verify-totp',
      ),
      body: jsonEncode({'pin': pin, 'totp': totp}),
      headers: {
        'Content-Type': 'application/json',
        'Authorization':
            'Basic ${base64Encode(utf8.encode('${AppSecrets.publicUsername}:${AppSecrets.publicPassword}'))}',
      },
    );

    if (response.statusCode == 200) {
      final responseData = jsonDecode(response.body) as Map<String, dynamic>;
      return _completeOtpLogin(responseData);
    } else if (response.statusCode == 404) {
      throw Exception(FlipperL10n.current.webAuthTotpNotFound);
    } else {
      throw Exception(FlipperL10n.current.webAuthInvalidTotp);
    }
  }

  Future<bool> _completeOtpLogin(Map<String, dynamic> responseData) async {
    final refreshToken = responseData['refreshToken'] as String?;
    if (refreshToken == null || refreshToken.isEmpty) {
      // Web needs a Supabase session for RLS, so there is nothing to fall back
      // on here — mobile gets by on `token` alone because it does not use
      // Supabase auth for its reads. Name the keys the server did send: which
      // ones are present is what says whether the account is unusual or the
      // endpoint stopped minting sessions. Keys only, never values.
      final keys = (responseData.keys.toList()..sort()).join(', ');
      debugPrint('verify-otp 200 without refreshToken; keys: [$keys]');
      throw Exception(
        'Signed in, but the server did not return a Supabase session '
        '(response fields: ${keys.isEmpty ? 'none' : keys}). '
        'Please report this — your account is fine.',
      );
    }

    final pinUserId = responseData['userId']?.toString().trim();

    final rawLoginKey = responseData['phoneNumber']?.toString().trim();
    final loginKey = rawLoginKey == null || rawLoginKey.isEmpty
        ? null
        : normalizeApiUserLoginKey(rawLoginKey);
    if (loginKey != null &&
        loginKey.isNotEmpty &&
        !isFlipperDittoLoginKey(loginKey)) {
      _ref.read(sessionLoginKeyProvider.notifier).state = loginKey;
      await SessionPersistence.save(loginKey: loginKey);
    }

    await _supabase.auth.setSession(refreshToken);
    await _fetchAndSaveUserProfile(loginKey: loginKey, pinUserId: pinUserId);
    final analytics = _ref.read(productAnalyticsProvider);
    // The Flipper user id, as in POS; never the login key (phone or email).
    await identifySession(
      analytics,
      source: 'auth_repository',
      userId: pinUserId,
    );
    await analytics.track(
      AnalyticsEvents.loginSuccess,
      properties: {
        'source': 'auth_repository',
        if (pinUserId != null) 'pin_user_id': pinUserId,
      },
    );
    unawaited(analytics.reloadFeatureFlags());
    return true;
  }

  /// Fetches the user profile from the API, saves it to Ditto, and caches
  /// it in memory so the business-selection screen can use it immediately.
  Future<void> _fetchAndSaveUserProfile({
    String? loginKey,
    String? pinUserId,
  }) async {
    try {
      final session = _supabase.auth.currentSession;
      if (session == null) {
        throw Exception('No active session found');
      }

      clearSessionBusinessSelection(_ref);
      await BusinessSelectionPersistence.clear();

      final resolvedLoginKey = loginKey ?? _ref.read(sessionLoginKeyProvider);
      final resolvedPinUserId =
          pinUserId ?? _ref.read(sessionApiUserIdProvider);
      final previousApiUserId =
          _ref.read(sessionApiUserIdProvider) ??
          await SessionPersistence.readApiUserId();

      final profile = await _userRepository.fetchAndSaveUserProfile(
        session,
        loginKey: resolvedLoginKey,
        pinUserId: resolvedPinUserId,
      );

      final canonicalUserId = profile.id.trim();
      if (previousApiUserId != null &&
          previousApiUserId.isNotEmpty &&
          previousApiUserId != canonicalUserId) {
        await resetSaleDeviceIdCache();
      }

      _ref.read(sessionApiUserIdProvider.notifier).state = canonicalUserId;
      await SessionPersistence.save(
        apiUserId: canonicalUserId,
        loginKey: _ref.read(sessionLoginKeyProvider),
      );

      final profilePhone = profile.phoneNumber.trim();
      if (profilePhone.isNotEmpty) {
        final normalizedPhone = normalizeApiUserLoginKey(profilePhone);
        _ref.read(sessionLoginKeyProvider.notifier).state = normalizedPhone;
        await SessionPersistence.save(loginKey: normalizedPhone);
      }

      final rawPayload = _userRepository.lastFetchedApiPayload;
      if (profile.hasBusinesses) {
        _ref.read(userProfileCacheProvider.notifier).state = profile;
        if (rawPayload != null) {
          _ref.read(userProfileApiPayloadCacheProvider.notifier).state =
              rawPayload;
        }
      } else {
        _ref.read(userProfileCacheProvider.notifier).state = null;
        _ref.read(userProfileApiPayloadCacheProvider.notifier).state = null;
      }

      _ref.invalidate(currentUserProfileProvider);

      if (canonicalUserId.isNotEmpty) {
        // Ditto init can take minutes on web/WASM — do not block Login Choices.
        unawaited(
          _kickoffDittoAfterLogin(
            userId: canonicalUserId,
            rawPayload: rawPayload,
            profile: profile,
          ),
        );
      }

      debugPrint('User profile fetched and cached successfully');
    } catch (e) {
      debugPrint('Error fetching user profile: $e');
      rethrow;
    }
  }

  Future<void> _kickoffDittoAfterLogin({
    required String userId,
    required Map<String, dynamic>? rawPayload,
    required UserProfile profile,
  }) async {
    try {
      await DittoBootstrap.ensureInitialized(_ref, userId: userId);
      if (rawPayload != null) {
        await _userRepository.persistProfileToDitto(
          apiPayload: rawPayload,
          profile: profile,
        );
      }
    } catch (e, st) {
      debugPrint('Background Ditto login setup failed: $e\n$st');
    }
  }
}
