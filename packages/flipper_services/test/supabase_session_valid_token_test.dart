import 'package:flipper_services/supabase_session_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Session _sessionExpiringIn(Duration fromNow) {
  final session = Session(
    accessToken: 'token',
    tokenType: 'bearer',
    user: User(
      id: 'user-1',
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      createdAt: DateTime.utc(2026).toIso8601String(),
    ),
  );
  session.expiresAt =
      DateTime.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;
  return session;
}

void main() {
  group('SupabaseSessionService.validAccessTokenOrNull', () {
    test('returns the token while the session is still good', () {
      expect(
        SupabaseSessionService.validAccessTokenOrNull(
          _sessionExpiringIn(const Duration(minutes: 30)),
        ),
        'token',
      );
    });

    test('never hands back an expired token', () {
      // The fallback used to return this token after a failed refresh, and
      // PostgREST rejected every request made with it ("JWT expired").
      expect(
        SupabaseSessionService.validAccessTokenOrNull(
          _sessionExpiringIn(const Duration(minutes: -5)),
        ),
        isNull,
      );
    });

    test('treats a token about to expire as gone', () {
      expect(
        SupabaseSessionService.validAccessTokenOrNull(
          _sessionExpiringIn(const Duration(seconds: 30)),
        ),
        isNull,
      );
    });

    test('returns null with no session', () {
      expect(SupabaseSessionService.validAccessTokenOrNull(null), isNull);
    });
  });
}
