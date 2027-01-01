import 'dart:async';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_services/proxy.dart';

/// Steps of the RRA item registration, reported as `stage` on a failure.
enum RraItemStage { saveItems, sarNumber, saveStockItems, saveStockMaster }

/// RRA refused an item registration step. Carries RRA's answer as values so
/// telemetry never has to read it back out of the message text.
class RraRegistrationException implements Exception {
  RraRegistrationException({
    required this.step,
    required this.itemName,
    required this.resultCd,
    required this.resultMsg,
  });

  /// RRA call, e.g. `saveItems`.
  final String step;
  final String itemName;
  final String resultCd;
  final String resultMsg;

  // Same text as before, so the save error message logic is unchanged.
  @override
  String toString() =>
      'Exception: RRA $step failed for $itemName: $resultMsg ($resultCd)';
}

/// RRA (or the VSDC in front of it) gave no answer: a reply without resultCd
/// ([RwApiResponse.isNoReply]) or a thrown 5xx/timeout/unreachable. Temporary:
/// the item is left resumable. Keeps the parent's toString on purpose:
/// hotelRraRejectedRegistration and the product-save message read it.
class RraNotAnsweringException extends RraRegistrationException {
  RraNotAnsweringException({
    required super.step,
    required super.itemName,
    required super.resultMsg,
    this.cause,
  }) : super(resultCd: RwApiResponse.noReplyCode);

  /// The thrown error behind it, if any (never sent to telemetry).
  final Object? cause;
}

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
    String? itemCd,
    String? itemTyCd,
    String? taxTyCd,
    int? attempt,
    String? trigger,
  }) {
    // No free text of any kind is sent: RRA's message and the exception text
    // can echo a product name or a price. Only RRA's code travels, plus a fixed
    // label for a few known codes. Any other error is reported by class only.
    final rra = error is RraRegistrationException ? error : null;
    _send(AnalyticsEvents.rraItemFailed, {
      'operation': operation,
      'stage': stage.name,
      'result_cd': rra?.resultCd,
      'result_label': rra == null ? null : _codeLabels[rra.resultCd],
      'error_type': error.runtimeType.toString(),
      'variant_id': variantId,
      'item_cd': itemCd,
      'item_ty_cd': itemTyCd,
      'tax_ty_cd': taxTyCd,
      'attempt': attempt,
      'trigger': trigger,
    });
  }

  /// A half-registered item was finished later, away from the save that
  /// started it. [trigger] is what ran it (`retry_60s`, `pay`, `after_sale`,
  /// `sweep`), [attempt] how many tries it took. Ids and codes only.
  static void resumed({
    required String trigger,
    required int attempt,
    String? variantId,
    String? itemCd,
  }) => _send(AnalyticsEvents.rraItemResumed, {
    'trigger': trigger,
    'attempt': attempt,
    'variant_id': variantId,
    'item_cd': itemCd,
  });

  /// Fixed text for RRA codes this app already handles elsewhere.
  static const _codeLabels = {
    '900': 'missing_header_information',
    '603': 'tourism_tax_not_registered',
    '913': 'code_value_error',
    '999': 'no_reply_from_tax_server',
  };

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
