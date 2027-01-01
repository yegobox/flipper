import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _FakeAnalytics extends Mock implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];
  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async => events.add((eventName, properties));
}

void main() {
  // Analytics is not registered here: reporting must still never throw, so a
  // product save can never fail (or wait) because of telemetry.
  test('reports never throw without analytics', () async {
    await services_locator.getIt.reset();
    RraItemTelemetry.registered(operation: 'create', variantId: 'v');
    RraItemTelemetry.skipped(operation: 'edit', reason: 'no_ebm_row');
    RraItemTelemetry.failed(
      operation: 'create',
      stage: RraItemStage.saveItems,
      error: Exception('RRA saveItems failed for X: Invalid (901)'),
      attempt: 2,
      trigger: 'sweep',
    );
    RraItemTelemetry.resumed(trigger: 'sweep', attempt: 1, variantId: 'v');
  });

  group('RraNotAnsweringException', () {
    test('is a registration failure with the no-reply code', () {
      final cause = StateError('timeout');
      final e = RraNotAnsweringException(
        step: 'saveItems',
        itemName: 'Juice',
        resultMsg: 'No reply',
        cause: cause,
      );
      expect(e, isA<RraRegistrationException>());
      expect(e.resultCd, RwApiResponse.noReplyCode);
      expect(e.resultCd, '999');
      expect(e.cause, same(cause));
      // The hotel rollback and the product-save message read this text.
      expect(
        e.toString(),
        RraRegistrationException(
          step: 'saveItems',
          itemName: 'Juice',
          resultCd: '999',
          resultMsg: 'No reply',
        ).toString(),
      );
      expect(
        e.toString(),
        'Exception: RRA saveItems failed for Juice: No reply (999)',
      );
    });
  });

  group('with analytics', () {
    late _FakeAnalytics analytics;

    setUp(() async {
      await services_locator.getIt.reset();
      analytics = _FakeAnalytics();
      services_locator.getIt.registerSingleton<ProductAnalytics>(analytics);
    });
    tearDown(() async => services_locator.getIt.reset());

    test('failed carries attempt and trigger, and no free text', () {
      RraItemTelemetry.failed(
        operation: 'create',
        stage: RraItemStage.saveStockItems,
        error: RraNotAnsweringException(
          step: 'saveStockItems',
          itemName: 'Secret product name',
          resultMsg: 'price 1500 rejected',
        ),
        variantId: 'v1',
        itemCd: 'RW2AMCT0000072',
        attempt: 3,
        trigger: 'retry_60s',
      );
      final (name, props) = analytics.events.single;
      expect(name, AnalyticsEvents.rraItemFailed);
      expect(props, {
        'operation': 'create',
        'stage': 'saveStockItems',
        'result_cd': '999',
        'result_label': 'no_reply_from_tax_server',
        'error_type': 'RraNotAnsweringException',
        'variant_id': 'v1',
        'item_cd': 'RW2AMCT0000072',
        'attempt': 3,
        'trigger': 'retry_60s',
        'feature_name': 'rra_item',
      });
    });

    test('failed leaves attempt and trigger out when unknown', () {
      RraItemTelemetry.failed(
        operation: 'edit',
        stage: RraItemStage.saveItems,
        error: StateError('boom'),
      );
      final (_, props) = analytics.events.single;
      expect(props.containsKey('attempt'), isFalse);
      expect(props.containsKey('trigger'), isFalse);
      expect(props['error_type'], 'StateError');
    });

    test('resumed sends ids and codes only', () {
      RraItemTelemetry.resumed(
        trigger: 'sweep',
        attempt: 2,
        variantId: 'v1',
        itemCd: 'RW2AMCT0000074',
      );
      final (name, props) = analytics.events.single;
      expect(name, AnalyticsEvents.rraItemResumed);
      expect(name, 'rra_item_resumed');
      expect(props, {
        'trigger': 'sweep',
        'attempt': 2,
        'variant_id': 'v1',
        'item_cd': 'RW2AMCT0000074',
        'feature_name': 'rra_item',
      });
    });

    test('resumed drops unknown ids', () {
      RraItemTelemetry.resumed(trigger: 'pay', attempt: 1);
      final (_, props) = analytics.events.single;
      expect(props.keys.toSet(), {'trigger', 'attempt', 'feature_name'});
    });
  });
}
