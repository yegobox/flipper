import 'package:flipper_dashboard/features/incoming_orders/widgets/receive_transfer_dialog.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Receiver with StockTransferReceiveLogic {}

const _dstStockId = 'sDst';

TransactionItem _line({
  String id = 'line-1',
  int requested = 5,
  int approved = 5,
}) => TransactionItem(
  id: id,
  name: 'Tea',
  qty: requested,
  price: 60,
  discount: 0,
  prc: 60,
  ttCatCd: 'B',
  variantId: 'vSrc',
  quantityRequested: requested,
  quantityApproved: approved,
);

InventoryRequest _request({
  bool receiptRequired = true,
  Map<String, TransferLineReceipt>? receipts,
  Map<String, String>? destVariants,
  List<TransactionItem>? items,
}) => InventoryRequest(
  id: 'req-1',
  mainBranchId: 'A',
  subBranchId: 'B',
  branchId: 'B',
  status: RequestStatus.approved,
  receiptRequired: receiptRequired,
  transactionItems: items ?? [_line()],
  destVariants: destVariants ?? {'line-1': 'vDst'},
  receipts: receipts,
);

Variant _dst() => Variant(
  id: 'vDst',
  name: 'Tea',
  branchId: 'B',
  productId: 'p1',
  taxTyCd: 'B',
  retailPrice: 60,
  stockId: _dstStockId,
);

void main() {
  late _Capella capella;
  late MockSyncStrategy strategy;
  late InventoryRequest stored;
  late List<Map<String, dynamic>> writes;

  setUpAll(() {
    registerFallbackValue(<Variant>[]);
  });

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    strategy = MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(MockBox());
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    when(() => strategy.current).thenReturn(capella);

    stored = _request();
    writes = [];
    when(
      () => capella.requests(requestId: any(named: 'requestId')),
    ).thenAnswer((_) async => [stored]);
    when(
      () => capella.updateStockRequestFields(
        requestId: any(named: 'requestId'),
        fields: any(named: 'fields'),
      ),
    ).thenAnswer((inv) async {
      writes.add(Map<String, dynamic>.from(inv.namedArguments[#fields] as Map));
    });
    when(() => capella.getVariant(id: 'vDst')).thenAnswer((_) async => _dst());
    when(() => capella.getStockById(id: _dstStockId)).thenAnswer(
      (_) async => Stock(id: _dstStockId, branchId: 'B', currentStock: 1),
    );
    when(
      () => capella.updateStock(
        stockId: any(named: 'stockId'),
        currentStock: any(named: 'currentStock'),
        appending: any(named: 'appending'),
        lastTouched: any(named: 'lastTouched'),
        ebmSynced: any(named: 'ebmSynced'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => capella.updateVariant(updatables: any(named: 'updatables')),
    ).thenAnswer((_) async => 1);
    // Receiving branch off EBM: no RRA leg in these tests.
    when(
      () => capella.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => null);
  });

  tearDown(() async => getIt.reset());

  Map<String, dynamic>? receiptOf(Map<String, dynamic> write) =>
      (write['receipts'] as Map?)?['line-1'] as Map<String, dynamic>?;

  group('receiveTransfer', () {
    test('adds only what arrived; the rest is lost in transit', () async {
      final result = await _Receiver().receiveTransfer(
        requestId: 'req-1',
        receivedByItemId: {'line-1': 4},
        userId: 'u1',
      );

      expect(result.receivedUnits, 4);
      expect(result.lostUnits, 1);
      expect(result.failedLines, 0);
      expect(result.fulfilled, isTrue);
      expect(result.rra.attempted, isFalse);

      // Claimed before any stock moves.
      expect(receiptOf(writes.first), {'received': 4, 'lost': 1});
      verify(
        () => capella.updateStock(
          stockId: _dstStockId,
          currentStock: 4,
          appending: true,
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: false,
        ),
      ).called(1);
      final done = writes.firstWhere((w) => w.containsKey('receivedAt'));
      expect(done['receivedBy'], 'u1');
      expect(done['status'], RequestStatus.fulfilled);
      expect(done['customerReceivedOrder'], isTrue);
    });

    test('a line left out counts as fully arrived', () async {
      final result = await _Receiver().receiveTransfer(requestId: 'req-1');
      expect(result.receivedUnits, 5);
      expect(result.lostUnits, 0);
    });

    test('asking for more than was sent is clamped', () async {
      final result = await _Receiver().receiveTransfer(
        requestId: 'req-1',
        receivedByItemId: {'line-1': 50},
      );
      expect(result.receivedUnits, 5);
    });

    test('nothing arrived: all lost, no stock moved', () async {
      final result = await _Receiver().receiveTransfer(
        requestId: 'req-1',
        receivedByItemId: {'line-1': 0},
      );
      expect(result.receivedUnits, 0);
      expect(result.lostUnits, 5);
      verifyNever(() => capella.getStockById(id: _dstStockId));
    });

    test('a second Receive finds nothing left and writes nothing', () async {
      stored = _request(
        receipts: {'line-1': const TransferLineReceipt(received: 5)},
      );

      final result = await _Receiver().receiveTransfer(requestId: 'req-1');

      expect(result.didAnything, isFalse);
      expect(writes, isEmpty);
    });

    test('a request from before the receive step is never credited', () async {
      stored = _request(receiptRequired: false);

      final result = await _Receiver().receiveTransfer(requestId: 'req-1');

      expect(result.didAnything, isFalse);
      expect(writes, isEmpty);
    });

    test('only part sent: received, but the request stays open', () async {
      stored = _request(items: [_line(requested: 5, approved: 2)]);

      final result = await _Receiver().receiveTransfer(requestId: 'req-1');

      expect(result.receivedUnits, 2);
      expect(result.fulfilled, isFalse);
      final done = writes.firstWhere((w) => w.containsKey('receivedAt'));
      expect(done.containsKey('status'), isFalse);
    });

    test('a line whose stock cannot be added gives its claim back', () async {
      stored = _request(destVariants: const {});

      final result = await _Receiver().receiveTransfer(
        requestId: 'req-1',
        receivedByItemId: {'line-1': 3},
      );

      expect(result.failedLines, 1);
      expect(result.receivedUnits, 0);
      expect(receiptOf(writes.first), {'received': 3, 'lost': 2});
      expect(receiptOf(writes.last), {'received': 0, 'lost': 0});
      expect(writes.any((w) => w.containsKey('receivedAt')), isFalse);
    });

    test('an unknown request is an error', () async {
      when(
        () => capella.requests(requestId: any(named: 'requestId')),
      ).thenAnswer((_) async => []);
      expect(
        () => _Receiver().receiveTransfer(requestId: 'nope'),
        throwsStateError,
      );
    });
  });

  group('ReceiveTransferDialog', () {
    Future<Map<String, int>?> open(
      WidgetTester tester,
      InventoryRequest request, {
      Future<void> Function()? interact,
    }) async {
      Map<String, int>? popped;
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  popped = await ReceiveTransferDialog.show(context, request);
                  closed = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      if (interact != null) await interact();
      expect(closed, isTrue);
      return popped;
    }

    testWidgets('confirms the full quantity by default', (tester) async {
      final arrived = await open(
        tester,
        _request(),
        interact: () async {
          expect(
            find.text(FlipperL10n.current.transferReceiveSent(5)),
            findsOne,
          );
          await tester.tap(find.byKey(const ValueKey('confirm-receipt')));
          await tester.pumpAndSettle();
        },
      );
      expect(arrived, {'line-1': 5});
    });

    testWidgets('shows the shortfall as lost while typing', (tester) async {
      final arrived = await open(
        tester,
        _request(),
        interact: () async {
          await tester.enterText(
            find.byKey(const ValueKey('arrived-line-1')),
            '2',
          );
          await tester.pump();
          expect(
            find.text(FlipperL10n.current.transferReceiveLost(3)),
            findsOne,
          );

          await tester.enterText(
            find.byKey(const ValueKey('arrived-line-1')),
            '99',
          );
          await tester.pump();
          expect(find.byKey(const ValueKey('lost-line-1')), findsNothing);

          await tester.tap(find.byKey(const ValueKey('confirm-receipt')));
          await tester.pumpAndSettle();
        },
      );
      expect(arrived, {'line-1': 5}, reason: 'clamped to what was sent');
    });

    testWidgets('cancel returns nothing', (tester) async {
      final arrived = await open(
        tester,
        _request(),
        interact: () async {
          await tester.tap(find.text(FlipperL10n.current.cancel));
          await tester.pumpAndSettle();
        },
      );
      expect(arrived, isNull);
    });
  });
}
