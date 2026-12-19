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

    test('a miss sends the words, capped', () {
      final long = 'x' * 60;
      SettingsTelemetry.searched(
        query: '  $long  ',
        resultCount: 0,
        surface: 'desktop',
        analytics: analytics,
      );
      final props = analytics.events.single.$2;
      expect(props['query'], 'x' * SettingsTelemetry.maxQueryLength);
      expect(props['query_length'], 60);
    });

    test('a short miss is sent whole; an empty query is not sent', () {
      SettingsTelemetry.searched(
        query: 'loyalty',
        resultCount: 0,
        surface: 'phone',
        analytics: analytics,
      );
      SettingsTelemetry.searched(
        query: '   ',
        resultCount: 0,
        surface: 'phone',
        analytics: analytics,
      );
      expect(analytics.events.single.$2['query'], 'loyalty');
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
