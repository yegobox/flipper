import 'dart:async';
import 'package:collection/collection.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:supabase_models/brick/models/inventory_request.model.dart';
import 'package:flipper_services/notifications/notification_handler.dart';
import 'package:flipper_services/notifications/utils/notification_utils.dart';
import 'package:flipper_services/storage/seen_requests_storage.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';

part 'orders_provider.g.dart';

@riverpod
class StockRequests extends _$StockRequests {
  int _limit = 50;
  String _status = RequestStatus.pending;
  String? _search;
  StreamSubscription<List<InventoryRequest>>? _subscription;
  StreamController<List<InventoryRequest>>? _controller;

  /// Bumped per setup; see [_isLatestSetup].
  int _setups = 0;

  @override
  Stream<List<InventoryRequest>> build({
    required String status,
    String? search,
  }) {
    _status = status;
    _search = search;
    // Rebuild on a branch switch: the requests below are this branch's.
    ref.watch(activeBranchProvider.select((b) => b.value?.id));

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      return const Stream.empty();
    }

    _controller = StreamController<List<InventoryRequest>>.broadcast();

    _setupSubscription(branchId);

    // Cancel subscription when provider is disposed
    ref.onDispose(() {
      _subscription?.cancel();
      _controller?.close();
    });

    return _controller!.stream;
  }

  Future<void> _setupSubscription(String branchId) async {
    final setup = ++_setups;
    final controller = _controller;
    await _subscription?.cancel();

    // Load previously seen request IDs
    Set<String> seenRequestIds = await SeenRequestsStorage.getSeenRequests();
    if (controller == null || !_isLatestSetup(setup, controller)) return;

    unawaited(_subscription?.cancel());
    _subscription = ProxyService.getStrategy(Strategy.capella)
        .requestsStream(
          branchId: branchId,
          filter: _status,
          search: _search,
          limit: _limit,
        )
        .distinct(const ListEquality().equals)
        .listen(
          (requests) {
            if (controller.isClosed) return;

            // Notification logic
            for (final request in requests) {
              if (!seenRequestIds.contains(request.id)) {
                if (_status == 'pending' || request.status == 'pending') {
                  Future.microtask(() async {
                    await NotificationHandler().showOrderNotification(request);
                    await SeenRequestsStorage.markAsSeen(request.id);
                  });
                }
                seenRequestIds.add(request.id);
              }
            }
            controller.add(requests);
          },
          onError: (error) {
            if (controller.isClosed) return;
            controller.addError(error);
          },
        );
  }

  /// A rebuild (branch switch) or [loadMore] can start a setup while an older
  /// one is still awaiting. Only the newest may install its subscription, or
  /// the older one would stream another branch into the current list and
  /// stay open for good.
  bool _isLatestSetup(
    int setup,
    StreamController<List<InventoryRequest>> controller,
  ) =>
      setup == _setups &&
      identical(controller, _controller) &&
      !controller.isClosed;

  void loadMore() {
    _limit += 50;
    final branchId = ProxyService.box.getBranchId();
    if (branchId != null) {
      _setupSubscription(branchId);
    }
  }
}

/// Outgoing / destination-side stock requests (this branch is [subBranchId]).
///
/// Used by Incoming Orders "Outgoing" tab and POS transfer destination alerts.
@riverpod
class OutgoingStockRequests extends _$OutgoingStockRequests {
  /// Alerts already raised in this run. Orders watches two of these lists at
  /// once (Outgoing and To receive), and each loads the stored "seen" ids on
  /// its own, so without this a dispatch would alert twice.
  static final Set<String> _alerted = {};

  int _limit = 50;
  String _status = RequestStatus.pending;
  String? _search;
  StreamSubscription<List<InventoryRequest>>? _subscription;
  StreamController<List<InventoryRequest>>? _controller;

  /// Bumped per setup; see [_isLatestSetup].
  int _setups = 0;

  @override
  Stream<List<InventoryRequest>> build({
    required String status,
    String? search,
  }) {
    _status = status;
    _search = search;
    // Rebuild on a branch switch: the requests below are this branch's.
    ref.watch(activeBranchProvider.select((b) => b.value?.id));

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      return const Stream.empty();
    }

    _controller = StreamController<List<InventoryRequest>>.broadcast();
    _setupSubscription(branchId);

    ref.onDispose(() {
      _subscription?.cancel();
      _controller?.close();
    });

    return _controller!.stream;
  }

  Future<void> _setupSubscription(String branchId) async {
    final setup = ++_setups;
    final controller = _controller;
    await _subscription?.cancel();

    Set<String> seenRequestIds = await SeenRequestsStorage.getSeenRequests();
    if (controller == null || !_isLatestSetup(setup, controller)) return;

    unawaited(_subscription?.cancel());
    _subscription = ProxyService.getStrategy(Strategy.capella)
        .requestsStreamOutgoing(
          branchId: branchId,
          filter: _status,
          search: _search,
          limit: _limit,
        )
        .distinct(const ListEquality().equals)
        .listen(
          (requests) {
            if (controller.isClosed) return;

            // Requesting branch: tell it once when stock is on the way to it.
            // It used to say "Stock received" for its own pending requests and
            // for approvals, before anything had arrived.
            for (final request in requests) {
              final key = transitNotificationKey(request.id);
              if (seenRequestIds.contains(key)) continue;
              if (!isTransferInTransit(request)) continue;
              seenRequestIds.add(key);
              if (!_alerted.add(key)) continue;
              Future.microtask(() async {
                await NotificationHandler().showStockTransferNotification(
                  requestId: request.id,
                  title: 'Stock on the way',
                  body: NotificationUtils.formatStockTransferBody(request),
                );
                await SeenRequestsStorage.markAsSeen(key);
              });
            }
            controller.add(requests);
          },
          onError: (error) {
            if (controller.isClosed) return;
            controller.addError(error);
          },
        );
  }

  /// A rebuild (branch switch) or [loadMore] can start a setup while an older
  /// one is still awaiting. Only the newest may install its subscription, or
  /// the older one would stream another branch into the current list and
  /// stay open for good.
  bool _isLatestSetup(
    int setup,
    StreamController<List<InventoryRequest>> controller,
  ) =>
      setup == _setups &&
      identical(controller, _controller) &&
      !controller.isClosed;

  void loadMore() {
    _limit += 50;
    final branchId = ProxyService.box.getBranchId();
    if (branchId != null) {
      _setupSubscription(branchId);
    }
  }
}

/// Seen-storage key for the "stock on the way" alert, separate from the
/// request id so a request first seen while pending still alerts on dispatch.
String transitNotificationKey(String requestId) => '$requestId:in-transit';
