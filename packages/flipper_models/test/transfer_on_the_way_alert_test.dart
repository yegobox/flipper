import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_routing/app.locator.dart' as routing;
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _Router extends Mock implements RouterService {}

class _Box extends Mock implements LocalStorage {}

class _Strategies extends Mock implements SyncStrategy {}

class _Capella extends Fake implements DatabaseSyncInterface {
  @override
  Stream<List<InventoryRequest>> requestsStreamOutgoing({
    required String branchId,
    String filter = RequestStatus.pending,
    String? search,
    int limit = 50,
  }) => Stream.value([
    InventoryRequest(
      id: 'on-the-way',
      mainBranchId: 'A',
      subBranchId: branchId,
      branchId: branchId,
      status: RequestStatus.approved,
      receiptRequired: true,
      transactionItems: [
        TransactionItem(
          id: 'l1',
          name: 'Rice',
          qty: 2,
          price: 1,
          discount: 0,
          prc: 1,
          ttCatCd: 'B',
          quantityRequested: 2,
          quantityApproved: 2,
        ),
      ],
    ),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Outgoing and To receive open together alert once', () async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    addTearDown(getIt.reset);
    final box = _Box();
    when(() => box.getBranchId()).thenReturn('B');
    final strategy = _Strategies();
    final capella = _Capella();
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    when(() => strategy.current).thenReturn(capella);
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    if (!routing.locator.isRegistered<RouterService>()) {
      routing.locator.registerSingleton<RouterService>(_Router());
    }

    final events = <StockTransferNotificationEvent>[];
    final sub = EventBus().on<StockTransferNotificationEvent>().listen(
      events.add,
    );
    addTearDown(sub.cancel);
    final container = ProviderContainer(
      overrides: [
        activeBranchProvider.overrideWith((ref) => const Stream.empty()),
      ],
    );
    addTearDown(container.dispose);

    final shown = <String, List<InventoryRequest>?>{};
    for (final status in [RequestStatus.pending, RequestStatus.inTransit]) {
      container.listen(
        outgoingStockRequestsProvider(status: status),
        (_, next) => shown[status] = next.value,
      );
    }
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    expect(shown[RequestStatus.pending], hasLength(1));
    expect(shown[RequestStatus.inTransit], hasLength(1));
    expect(events.map((e) => e.requestId), ['on-the-way']);
  });
}
