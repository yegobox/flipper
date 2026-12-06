import 'dart:convert';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_web/repositories/signup_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_product_analytics.dart';

// flutter test test/repositories/signup_repository_test.dart
//
// Once apihub has created the business, nothing analytics does may change
// what registerBusiness returns: the caller needs the new business id.

class _Analytics extends FakeProductAnalytics {
  _Analytics({this.fails = false});

  final bool fails;
  final events = <(String, Map<String, Object?>)>[];

  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async {
    events.add((eventName, properties));
    if (fails) throw StateError('analytics is down');
  }
}

void main() {
  late List<http.Request> requests;

  SignupRepository repositoryAnswering(
    String body,
    ProductAnalytics analytics,
  ) => http.runWithClient(
    () => SignupRepository(analytics: analytics),
    () => MockClient((request) async {
      requests.add(request);
      return http.Response(body, 201);
    }),
  );

  Future<Map<String, dynamic>> register(SignupRepository repo) =>
      repo.registerBusiness(
        username: 'newshop',
        fullName: 'New Shop',
        businessTypeId: '1',
        tinNumber: '123456789',
        country: 'Rwanda',
        phoneNumber: '+250788123456',
        userId: 7,
      );

  setUp(() => requests = []);

  test('a failing analytics call still returns the new business', () async {
    final analytics = _Analytics(fails: true);
    final repo = repositoryAnswering(
      jsonEncode({'id': 'biz-1', 'name': 'newshop'}),
      analytics,
    );

    final result = await register(repo);
    await pumpEventQueue();

    expect(result, {'id': 'biz-1', 'name': 'newshop'});
    // One completion event, not a second one from a fallback path.
    expect(analytics.events, hasLength(1));
  });

  test('signup_completed carries the business id and group', () async {
    final analytics = _Analytics();
    final repo = repositoryAnswering(jsonEncode({'id': 'biz-1'}), analytics);

    await register(repo);

    final (name, properties) = analytics.events.single;
    expect(name, AnalyticsEvents.signupCompleted);
    expect(properties[AnalyticsProperties.businessId], 'biz-1');
    expect(properties[AnalyticsGroups.property], {
      AnalyticsGroups.business: 'biz-1',
    });
    expect(properties['business_type_id'], '1');
    expect(properties['country'], 'Rwanda');
  });

  test('an unreadable reply falls back to the raw body, tracked once '
      'without a business id', () async {
    final analytics = _Analytics();
    final repo = repositoryAnswering('created', analytics);

    final result = await register(repo);

    expect(result, {'statusCode': 201, 'body': 'created'});
    final (name, properties) = analytics.events.single;
    expect(name, AnalyticsEvents.signupCompleted);
    expect(properties.containsKey(AnalyticsProperties.businessId), isFalse);
  });

  test(
    'apihub is told the signup came from the web, and in which locale',
    () async {
      final repo = repositoryAnswering(
        jsonEncode({'id': 'biz-1'}),
        _Analytics(),
      );

      await register(repo);

      final headers = requests.single.headers;
      expect(headers['X-Flipper-Platform'], 'web');
      expect(headers['X-Flipper-Locale'], isNotEmpty);
    },
  );
}
