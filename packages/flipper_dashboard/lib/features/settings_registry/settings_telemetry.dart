import 'dart:async';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';

/// Usage of each setting, so the ones nobody touches can be found and retired
/// (see `docs/settings_registry.md`).
///
/// Everything goes out as `feature_used` with `module: settings`, which the
/// PostHog module dashboards already break down, plus `settings_search`.
abstract final class SettingsTelemetry {
  /// Longest zero-result query sent. Settings searches are a word or two; the
  /// cap keeps anything pasted by mistake out of analytics.
  static const int maxQueryLength = 40;

  /// A switch changed. [value] is sent only when it is a plain bool.
  static void changed(
    SettingsEntry entry,
    Object? value, {
    ProductAnalytics? analytics,
  }) => trackFeatureUsed(
    'settings',
    action: 'changed',
    properties: {'setting_id': entry.id, if (value is bool) 'value': value},
    analytics: analytics,
  );

  /// A link or panel was opened.
  static void opened(SettingsEntry entry, {ProductAnalytics? analytics}) =>
      trackFeatureUsed(
        'settings',
        action: 'opened',
        properties: {'setting_id': entry.id},
        analytics: analytics,
      );

  /// A finished search. The text itself is sent only when nothing matched:
  /// those are the settings people look for and cannot find.
  static void searched({
    required String query,
    required int resultCount,
    required String surface,
    ProductAnalytics? analytics,
  }) {
    final target = analytics ?? FlipperAnalytics.maybeInstance;
    final text = query.trim();
    if (target == null || text.isEmpty) return;
    unawaited(
      target
          .track(
            AnalyticsEvents.settingsSearch,
            properties: {
              'surface': surface,
              'query_length': text.length,
              'result_count': resultCount,
              if (resultCount == 0)
                'query': text.length > maxQueryLength
                    ? text.substring(0, maxQueryLength)
                    : text,
            },
          )
          .catchError((Object _) {}),
    );
  }
}

/// Sends [SettingsTelemetry.searched] once typing pauses, not per keystroke.
class SettingsSearchReporter {
  SettingsSearchReporter({
    required this.surface,
    this.delay = const Duration(milliseconds: 1200),
    this.analytics,
  });

  final String surface;
  final Duration delay;
  final ProductAnalytics? analytics;
  Timer? _timer;

  void onQuery(String query, int resultCount) {
    _timer?.cancel();
    if (query.trim().isEmpty) return;
    _timer = Timer(
      delay,
      () => SettingsTelemetry.searched(
        query: query,
        resultCount: resultCount,
        surface: surface,
        analytics: analytics,
      ),
    );
  }

  void dispose() => _timer?.cancel();
}
