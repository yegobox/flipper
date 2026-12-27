import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/services/branch_transfer_service.dart';
import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'test_helpers/mocks.dart';

TransactionItem _line(String id) => TransactionItem(
  id: id,
  name: 'Soap',
  transactionId: 't1',
  variantId: 'v1',
  branchId: 'b1',
  qty: 2,
  price: 500,
  discount: 0,
  prc: 500,
  ttCatCd: 'B',
  active: true,
);

/// The approval has its own tests (stock_request_approval_test.dart).
class _ApprovedTransfer extends BranchTransferService {
  _ApprovedTransfer({required super.sendSms});

  @override
  Future<bool> approveRequest({
    required InventoryRequest request,
    required BuildContext context,
    bool suppressCompletionSnackbars = false,
    bool askForPartial = true,
    ApprovalReport? report,
    TransferDriver? driver,
  }) async => true;
}

void main() {
  testWidgets('the SMS quotes the reference Orders shows, not the whole id', (
    tester,
  ) async {
    final request = InventoryRequest(
      id: '8f4c2a1b-7d3e-4c55-9a10-2b6f0c9d1e77',
      branchId: 'b2',
      mainBranchId: 'b1',
      subBranchId: 'b2',
      branch: Branch(id: 'b2', name: 'Remera', businessId: 'biz-1'),
      transactionItems: [_line('saved-1')],
    );
    final capella = MockDatabaseSync();
    when(() => capella.batchGetVariantsByIds(['v1'])).thenAnswer(
      (_) async => {
        'v1': Variant(id: 'v1', name: 'Soap', branchId: 'b1', stockId: 's1'),
      },
    );
    when(() => capella.batchGetStocksByIds(['s1'])).thenAnswer(
      (_) async => {'s1': Stock(id: 's1', branchId: 'b1', currentStock: 10)},
    );
    when(
      () => capella.createStockRequest(
        any(),
        mainBranchId: 'b1',
        subBranchId: 'b2',
      ),
    ).thenAnswer((_) async => request.id);
    when(
      () => capella.requests(requestId: request.id),
    ).thenAnswer((_) async => [request]);
    final strategy = MockSyncStrategy();
    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);
    await getIt.reset();
    addTearDown(getIt.reset);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');

    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );

    final sent = <(String, String)>[];
    await _ApprovedTransfer(
      sendSms:
          ({
            required receiverBranchId,
            required orderDetails,
            required requesterPhone,
          }) async => sent.add((receiverBranchId, orderDetails)),
    ).confirmBranchTransfer(
      context: context,
      items: [_line('saved-1')],
      sourceBranchId: 'b1',
      destinationBranchId: 'b2',
    );

    final (branchId, text) = sent.single;
    expect(branchId, 'b2');
    expect(requestReference(request), '#8F4C2');
    expect(text, contains('(#8F4C2)'));
  });

  testWidgets(
    'a cart with unsaved lines is refused before anything is written',
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      );

      // No ProxyService is set up: the guard has to fire before the first
      // store call, or this test would fail on that call instead.
      await expectLater(
        BranchTransferService().confirmBranchTransfer(
          context: context,
          items: [_line('saved-1'), _line('${OptimisticCartIds.prefix}t1:v1')],
          sourceBranchId: 'b1',
          destinationBranchId: 'b2',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            FlipperL10n.current.branchTransferCartStillSaving,
          ),
        ),
      );
    },
  );
}
