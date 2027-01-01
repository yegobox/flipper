import 'dart:convert';

import 'package:flipper_services/locator.dart';
import 'package:flipper_services/supabase_session_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide LocalStorage;
import 'package:supabase_models/brick/repository/storage.dart';

// ensureAccessToken against a scripted auth server: a token the server has
// just issued is always used (even when a clock running ahead calls it
// expired), and an expired cached token is never handed back once every auth
// call has failed.

class _Box extends Mock implements LocalStorage {}

String _token({required int expiresInSeconds, String salt = ''}) {
  final exp =
      DateTime.now()
          .add(Duration(seconds: expiresInSeconds))
          .millisecondsSinceEpoch ~/
      1000;
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'exp': exp, 's': salt})),
  );
  return 'header.$payload.signature';
}

String _session({required int expiresInSeconds, String salt = ''}) =>
    jsonEncode({
      'access_token': _token(expiresInSeconds: expiresInSeconds, salt: salt),
      'token_type': 'bearer',
      'refresh_token': 'refresh-$salt',
      'user': {'id': 'user-a', 'created_at': DateTime.now().toIso8601String()},
    });

const _rejected = (400, '{"error":"invalid_grant","error_description":"no"}');

/// Answers refresh, password sign-in and sign-up from per-route scripts.
class _AuthServer extends http.BaseClient {
  final refresh = <(int, String)>[];
  final password = <(int, String)>[];
  final signup = <(int, String)>[];
  final calls = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final grant = request.url.queryParameters['grant_type'];
    final route = request.url.path.endsWith('/signup')
        ? 'signup'
        : grant == 'refresh_token'
        ? 'refresh'
        : grant == 'password'
        ? 'password'
        : 'other';
    calls.add(route);
    final script = switch (route) {
      'refresh' => refresh,
      'password' => password,
      'signup' => signup,
      _ => <(int, String)>[],
    };
    final (status, body) = script.isEmpty ? (200, '{}') : script.removeAt(0);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: request,
      headers: const {'content-type': 'application/json'},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late _AuthServer server;
  late GoTrueClient auth;
  late _Box box;

  setUpAll(() async {
    server = _AuthServer();
    await Supabase.initialize(
      url: 'https://project.supabase.co',
      anonKey: 'anon-key',
      httpClient: server,
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
    auth = Supabase.instance.client.auth;
  });

  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    await getIt.reset();
    box = _Box();
    getIt.registerSingleton<LocalStorage>(box);
    when(() => box.getUserPhone()).thenReturn('till@example.com');
    server
      ..refresh.clear()
      ..password.clear()
      ..signup.clear()
      ..calls.clear();
    // An expired cached session, as a till has after a night asleep.
    await auth.setInitialSession(_session(expiresInSeconds: -600));
    server.calls.clear();
  });

  test('uses a refreshed token', () async {
    server.refresh.add((200, _session(expiresInSeconds: 3600, salt: 'r')));

    final token = await SupabaseSessionService.ensureAccessToken();

    expect(token, auth.currentSession!.accessToken);
    expect(server.calls, ['refresh']);
  });

  test(
    'uses a refreshed token even when the device clock calls it expired',
    () async {
      // Clock ahead: the server's brand-new token already looks expired here.
      server.refresh.add((200, _session(expiresInSeconds: -60, salt: 'ahead')));

      final token = await SupabaseSessionService.ensureAccessToken();

      expect(token, isNotNull);
      expect(token, auth.currentSession!.accessToken);
      expect(server.calls, ['refresh'], reason: 'no needless password sign-in');
    },
  );

  test('signs in when the refresh fails', () async {
    server
      ..refresh.add(_rejected)
      ..password.add((200, _session(expiresInSeconds: 3600, salt: 'p')));

    final token = await SupabaseSessionService.ensureAccessToken();

    expect(token, auth.currentSession!.accessToken);
    expect(server.calls, ['refresh', 'password']);
  });

  test('signs up and in when the account does not exist yet', () async {
    server
      ..refresh.add(_rejected)
      ..password.add(_rejected)
      ..signup.add((200, _session(expiresInSeconds: 3600, salt: 'u')))
      ..password.add((200, _session(expiresInSeconds: 3600, salt: 'p2')));

    final token = await SupabaseSessionService.ensureAccessToken();

    expect(token, auth.currentSession!.accessToken);
    expect(server.calls, ['refresh', 'password', 'signup', 'password']);
  });

  test(
    'never hands back the expired token when every auth call fails',
    () async {
      server
        ..refresh.add(_rejected)
        ..password.add(_rejected)
        ..signup.add(_rejected);

      final token = await SupabaseSessionService.ensureAccessToken();

      expect(
        token,
        isNull,
        reason: 'the cached token is expired; PostgREST would reject it',
      );
    },
  );

  test('returns null without a login key to sign in with', () async {
    when(() => box.getUserPhone()).thenReturn(null);
    server.refresh.add(_rejected);

    expect(await SupabaseSessionService.ensureAccessToken(), isNull);
  });
}
