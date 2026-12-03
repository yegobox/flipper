import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/utils/inventory_request_doc.dart';
import 'package:flipper_web/services/ditto_service.dart';

/// One stock request, live: the phone's transfer detail page follows it
/// through approve, dispatch and receive without going back to the list.
mixin CapellaStockRequestWatchMixin implements StockInterface {
  DittoService get dittoService;

  /// The Ditto instance; tests hand in a fake here.
  dynamic get dittoHandle => dittoService.dittoInstance;

  @override
  Stream<InventoryRequest?> requestStream({required String requestId}) {
    final ditto = dittoHandle;
    if (ditto == null || requestId.isEmpty) return Stream.value(null);

    const query = 'SELECT * FROM stock_requests WHERE _id = :id';
    final arguments = {'id': requestId};
    final prepared = prepareDqlSyncSubscription(query, arguments);
    final dynamic subscription = ditto.sync.registerSubscription(
      prepared.dql,
      arguments: prepared.arguments,
    );
    late final StreamController<InventoryRequest?> controller;
    TrackedDittoObserver? observer;
    controller = StreamController<InventoryRequest?>(
      onCancel: () {
        observer?.cancel();
        subscription.cancel();
      },
    );
    observer = registerTrackedObserver<dynamic>(
      ditto: ditto,
      name: 'stockRequestById',
      collection: 'stock_requests',
      query: query,
      arguments: arguments,
      onChange: (dynamic result) {
        if (controller.isClosed) return;
        try {
          controller.add(
            (result.items as List).isEmpty
                ? null
                : inventoryRequestFromDitto(
                    Map<String, dynamic>.from(
                      (result.items as List).first.value as Map,
                    ),
                  ),
          );
        } catch (e) {
          talker.error('Error in stock request stream: $e');
        }
      },
    );
    return controller.stream;
  }
}
