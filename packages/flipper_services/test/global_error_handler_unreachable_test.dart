import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_services/GlobalLogError.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:supabase_models/brick/repository/auth_refreshing_client.dart';

// A PostgREST call that never got an answer used to reach PostHog as an
// anonymous "501 unknown internal error" exception with no app frames. It is
// now one `supabase_unreachable` event that names the table.

class _Recorder implements ProductAnalytics {
  final exceptions = <Object>[];
  final events = <(String, Map<String, Object?>)>[];

  @override
  Future<void> captureException(
    Object error, {
    StackTrace? stackTrace,
    Map<String, Object?> properties = const {},
  }) async {
    exceptions.add(error);
  }

  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async {
    events.add((eventName, properties));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PostgrestException _unreachable() => const PostgrestException(
  code: supabaseUnreachableCode,
  message:
      'Could not reach server (SocketException) for GET /rest/v1/businesses',
);

void main() {
  late _Recorder posthog;

  setUp(() {
    GlobalErrorHandler.resetReportTallies();
    posthog = _Recorder();
    GlobalErrorHandler.analyticsOverride = posthog;
  });

  tearDown(() => GlobalErrorHandler.analyticsOverride = null);

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('an unreachable Supabase is an event, not an exception', () async {
    await GlobalErrorHandler.logError(
      _unreachable(),
      stackTrace: StackTrace.current,
      type: 'platform_error',
    );
    await settle();

    expect(posthog.exceptions, isEmpty);
    final (name, props) = posthog.events.single;
    expect(name, 'supabase_unreachable');
    expect(props, {
      'exception_type': 'SocketException',
      'method': 'GET',
      'table': 'businesses',
      'error_type': 'platform_error',
    });
  });

  test('other PostgREST errors still go to error tracking', () async {
    await GlobalErrorHandler.logError(
      const PostgrestException(code: 'PGRST303', message: 'JWT expired'),
      stackTrace: StackTrace.current,
    );
    await settle();

    expect(posthog.exceptions, hasLength(1));
    expect(posthog.events, isEmpty);
  });

  test('an unexpected message still counts, without the details', () {
    expect(
      GlobalErrorHandler.supabaseUnreachableProperties(
        const PostgrestException(code: supabaseUnreachableCode, message: '?'),
      ),
      {'exception_type': null, 'method': null, 'table': null},
    );
    expect(
      GlobalErrorHandler.supabaseUnreachableProperties(StateError('x')),
      isNull,
    );
  });

  test('HEAD requests and RPCs are classified too', () {
    // postgrest never parses a HEAD body: the code is the status.
    expect(
      GlobalErrorHandler.supabaseUnreachableProperties(
        const PostgrestException(
          code: '503',
          message:
              '{"code":"$supabaseUnreachableCode","message":"Could not '
              'reach server (ClientException) for HEAD /rest/v1/stocks"}',
        ),
      ),
      {
        'exception_type': 'ClientException',
        'method': 'HEAD',
        'table': 'stocks',
      },
    );
    expect(
      GlobalErrorHandler.supabaseUnreachableProperties(
        const PostgrestException(
          code: supabaseUnreachableCode,
          message:
              'Could not reach server (TimeoutException) for POST '
              '/rest/v1/rpc/reserve_sku_block',
        ),
      ),
      {
        'exception_type': 'TimeoutException',
        'method': 'POST',
        'table': 'rpc:reserve_sku_block',
      },
    );
  });

  test('before analytics starts, the event is dropped quietly', () async {
    GlobalErrorHandler.analyticsOverride = null;
    final heldBefore = earlyExceptionCount;

    await GlobalErrorHandler.logError(
      _unreachable(),
      stackTrace: StackTrace.current,
    );
    await settle();

    expect(
      earlyExceptionCount,
      heldBefore,
      reason: 'not buffered as an exception either',
    );
  });
}
