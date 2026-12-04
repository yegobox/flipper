import 'dart:async';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_services/proxy.dart';

/// Steps of the RRA item registration, reported as `stage` on a failure.
enum RraItemStage { saveItems, sarNumber, saveStockItems, saveStockMaster }

/// PostHog reports of whether a product reached RRA.
///
/// Fire-and-forget and never throws: nothing here waits on the network, so
/// saving a product offline behaves exactly as before (PostHog queues events
/// until the device is back online). No product names or prices are sent.
abstract final class RraItemTelemetry {
  static void registered({
    required String operation,
    String? variantId,
    String? itemCd,
    String? itemTyCd,
    String? taxTyCd,
  }) => _send(AnalyticsEvents.rraItemRegistered, {
    'operation': operation,
    'variant_id': variantId,
    'item_cd': itemCd,
    'item_ty_cd': itemTyCd,
    'tax_ty_cd': taxTyCd,
  });

  static void skipped({
    required String operation,
    required String reason,
    String? variantId,
  }) => _send(AnalyticsEvents.rraItemSkipped, {
    'operation': operation,
    'reason': reason,
    'variant_id': variantId,
  });

  static void failed({
    required String operation,
    required RraItemStage stage,
    required Object error,
    String? variantId,
    String? itemName,
    String? itemCd,
    String? itemTyCd,
    String? taxTyCd,
  }) {
    // Only RRA's own answer is sent, never the exception text, which can carry
    // a product name ("... failed for <name>: <msg> (<cd>)"). Anything that is
    // not an RRA answer is reported by class only.
    final m = RegExp(
      r'^Exception: RRA \w+ failed for (.*?): (.*) \((\w+)\)$',
      dotAll: true,
    ).firstMatch(error.toString());
    final name = (itemName ?? m?.group(1) ?? '').trim();
    _send(AnalyticsEvents.rraItemFailed, {
      'operation': operation,
      'stage': stage.name,
      'result_cd': m?.group(3),
      'result_msg': m == null ? null : _cap(_redact(m.group(2)!, name)),
      'error_type': error.runtimeType.toString(),
      'variant_id': variantId,
      'item_cd': itemCd,
      'item_ty_cd': itemTyCd,
      'tax_ty_cd': taxTyCd,
    });
  }

  /// RRA can echo our own text back (`Invalid Tin Number <item name>`).
  static String _redact(String msg, String name) {
    if (name.isEmpty) return msg;
    return msg.replaceAll(
      RegExp(RegExp.escape(name), caseSensitive: false),
      '<item>',
    );
  }

  static String _cap(String s) => s.length <= 300 ? s : s.substring(0, 300);

  static void _send(String event, Map<String, Object?> props) {
    try {
      props.removeWhere((_, v) => v == null);
      unawaited(
        ProxyService.productAnalytics
            .track(event, properties: {...props, 'feature_name': 'rra_item'})
            .catchError((_) {}),
      );
    } catch (_) {
      // Telemetry must never affect a save.
    }
  }
}
