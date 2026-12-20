import 'dart:async';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_catalog.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_telemetry.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every event instead of sending it.
class _Recorder implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];

  @override
  Future<void> track(
    String event, {
    Map<String, Object?> properties = const {},
  }) async => events.add((event, Map.of(properties)));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Recorder analytics;
  final decimals = settingsEntryById('sales.decimals')!;
  final users = settingsEntryById('account.users')!;

  setUp(() => analytics = _Recorder());

  test('a switch change is feature_used/settings/changed with its id', () {
    SettingsTelemetry.changed(decimals, true, analytics: analytics);
    expect(analytics.events.single.$1, AnalyticsEvents.featureUsed);
    expect(analytics.events.single.$2, {
      'setting_id': 'sales.decimals',
      'value': true,
      AnalyticsProperties.module: 'settings',
      AnalyticsProperties.action: 'changed',
    });
  });

  group('a switch reports only once its change went through', () {
    setUp(() => SettingsTelemetry.debugAnalytics = analytics);
    tearDown(() => SettingsTelemetry.debugAnalytics = null);

    test('a plain handler is reported at once', () {
      SettingsTelemetry.changedWhenApplied(decimals, true, (_) {});
      expect(analytics.events, hasLength(1));
    });

    test('an async handler is reported when it finishes', () async {
      final done = Completer<void>();
      SettingsTelemetry.changedWhenApplied(decimals, true, (_) => done.future);
      expect(analytics.events, isEmpty);
      done.complete();
      await pumpEventQueue();
      expect(analytics.events.single.$2['setting_id'], 'sales.decimals');
    });

    test('a cancelled change (false) sends nothing', () async {
      final pin = settingsEntryById('security.admin_pin')!;
      SettingsTelemetry.changedWhenApplied(pin, false, (_) async => false);
      SettingsTelemetry.changedWhenApplied(pin, false, (_) => false);
      await pumpEventQueue();
      expect(analytics.events, isEmpty);
    });
  });

  test('only a plain bool value is sent', () {
    SettingsTelemetry.changed(decimals, 'secret', analytics: analytics);
    expect(analytics.events.single.$2.containsKey('value'), isFalse);
  });

  test('an open is feature_used/settings/opened', () {
    SettingsTelemetry.opened(users, analytics: analytics);
    expect(analytics.events.single.$2, {
      'setting_id': 'account.users',
      AnalyticsProperties.module: 'settings',
      AnalyticsProperties.action: 'opened',
    });
  });

  group('search', () {
    test('a hit sends counts, never the words', () {
      SettingsTelemetry.searched(
        query: 'vat',
        resultCount: 2,
        surface: 'phone',
        analytics: analytics,
      );
      expect(analytics.events.single.$1, AnalyticsEvents.settingsSearch);
      expect(analytics.events.single.$2, {
        'surface': 'phone',
        'query_length': 3,
        'result_count': 2,
      });
    });

    test('a miss sends counts too, never the words', () {
      // A search that finds no setting is often a name, phone or email.
      for (final query in ['0788123456', 'jane@example.com', 'Jane Doe']) {
        SettingsTelemetry.searched(
          query: '  $query  ',
          resultCount: 0,
          surface: 'desktop',
          analytics: analytics,
        );
      }
      expect(analytics.events, hasLength(3));
      for (final (_, props) in analytics.events) {
        expect(props.keys, {'surface', 'query_length', 'result_count'});
        expect(props.values.whereType<String>(), ['desktop']);
      }
      expect(analytics.events.first.$2['query_length'], 10);
    });

    test('an empty query is not sent', () {
      SettingsTelemetry.searched(
        query: '   ',
        resultCount: 0,
        surface: 'phone',
        analytics: analytics,
      );
      expect(analytics.events, isEmpty);
    });

    test('nothing is sent without analytics', () {
      expect(
        () => SettingsTelemetry.searched(
          query: 'vat',
          resultCount: 1,
          surface: 'phone',
        ),
        returnsNormally,
      );
    });

    testWidgets('the reporter sends once typing pauses', (tester) async {
      final reporter = SettingsSearchReporter(
        surface: 'phone',
        analytics: analytics,
      );
      reporter.onQuery('v', 9);
      reporter.onQuery('va', 4);
      reporter.onQuery('vat', 2);
      await tester.pump(const Duration(milliseconds: 500));
      expect(analytics.events, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(analytics.events.single.$2['result_count'], 2);

      reporter.onQuery('pin', 3);
      reporter.onQuery('', 0); // cleared before the pause: nothing sent
      await tester.pump(const Duration(seconds: 2));
      expect(analytics.events, hasLength(1));

      reporter.onQuery('logo', 1);
      reporter.dispose();
      await tester.pump(const Duration(seconds: 2));
      expect(analytics.events, hasLength(1));
    });
  });
}
