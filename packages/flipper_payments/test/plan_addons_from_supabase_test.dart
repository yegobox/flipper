import 'dart:convert';

import 'package:flipper_payments/flipper_payments.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// When Ditto is not ready or has no plan, the plan is read from Supabase.
/// That read must carry the add-ons as the Ditto read does: the paywall saves
/// the plan it was given, so a plan read without HR is saved without HR.
void main() {
  /// A legacy Business + HR row with no stored price.
  const row = {
    'id': 'plan-legacy',
    'business_id': 'biz-1',
    'selected_plan': 'Business',
    'plan_template_id': 'tpl-business',
    'total_price': null,
    'payment_method': 'MTNMOMO',
    'rule': 'monthly',
    'addons': [
      {
        'id': 'addon-1',
        'plan_id': 'plan-legacy',
        'addon_name': 'HR',
        'created_at': '2026-01-05T10:00:00Z',
      },
    ],
  };

  group('Plan.fetchFromSupabase', () {
    late List<Uri> requests;

    SupabaseClient client(Object? body) => SupabaseClient(
      'https://example.supabase.co',
      'anon-key',
      httpClient: MockClient((req) async {
        requests.add(req.url);
        // maybeSingle reads a list of at most one row.
        return http.Response(
          jsonEncode([?body]),
          200,
          request: req,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    setUp(() => requests = []);

    test('asks for the plan row with its add-ons embedded', () async {
      final plan = await Plan.fetchFromSupabase('biz-1', client: client(row));

      final url = requests.single;
      expect(url.path, '/rest/v1/plans');
      expect(url.queryParameters['select'], '*,addons(*)');
      expect(url.queryParameters['business_id'], 'eq.biz-1');

      expect(plan, isNotNull);
      expect(plan!.id, 'plan-legacy');
      expect(plan.totalPrice, isNull);
      expect(plan.addons!.map((a) => a.addonName), ['HR']);
      final hr = plan.addons!.single;
      expect(hr.id, 'addon-1');
      expect(hr.planId, 'plan-legacy');
      expect(hr.createdAt, DateTime.utc(2026, 1, 5, 10));
    });

    test('a business with no plan row reads as null', () async {
      expect(
        await Plan.fetchFromSupabase('biz-1', client: client(null)),
        isNull,
      );
    });
  });

  test('with no client given it uses the app\'s Supabase client', () {
    // Not initialised in a unit test, so reaching for it fails.
    expect(() => Plan.fetchFromSupabase('biz-1'), throwsA(anything));
  });

  group('Plan.fromSupabaseJson add-ons', () {
    test('a row without the embed has no add-ons', () {
      final plan = Plan.fromSupabaseJson(const {'id': 'p1'});
      expect(plan.addons, isEmpty);
    });

    test('an add-on with no created_at keeps it null', () {
      final plan = Plan.fromSupabaseJson(const {
        'id': 'p1',
        'addons': [
          {'id': 'a1', 'plan_id': 'p1', 'addon_name': 'HR'},
        ],
      });
      expect(plan.addons!.single.createdAt, isNull);
    });
  });
}
