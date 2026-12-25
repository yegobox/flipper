import 'package:flipper_dashboard/features/incoming_orders/widgets/receive_transfer_dialog.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_dashboard/utils/branch_transfer_stock.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Receiver with StockTransferReceiveLogic {
  _Receiver(this.transferStore, {this.device = 'me'});

  @override
  final DatabaseSyncInterface transferStore;
  final String device;

  @override
  Future<String> transferDeviceId() async => device;
}

/// A widget host: its store is read through `ref`, which throws once the
/// widget is unmounted.
class _WidgetHost with StockTransferReceiveLogic {
  _WidgetHost(this._store);

  final DatabaseSyncInterface _store;
  bool unmounted = false;

  @override
  DatabaseSyncInterface get transferStore {
    if (unmounted) {
      throw StateError(
        'Using "ref" when a widget is about to or has been unmounted is unsafe.',
      );
    }
    return _store;
  }

  @override
  Future<String> transferDeviceId() async => 'me';
}

const _dstStockId = 'sDst';

String? _lost(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('lost-line-1'))).data;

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

Map<String, dynamic> _claim({
  required String device,
  required int received,
  int lost = 0,
  required DateTime at,
  bool credited = true,
  String batch = 'b0',
  String? stockId,
}) => {
  'line': 'line-1',
  'received': received,
  'lost': lost,
  'device': device,
  'batch': batch,
  'at': at.toIso8601String(),
  'credited': credited,
  'voided': false,
  'destVariantId': 'vDst',
  'stockId': ?stockId,
};

/// A stored `04` for [batch] at the receiving branch.
Map<String, dynamic> _inLeg(String batch, {required String status}) =>
    TransferRraLeg(
      id: 'in_$batch',
      kind: TransferRraLeg.inKind,
      branchId: 'B',
      sarNo: 7,
      status: status,
      attemptedAt: DateTime.now().toUtc(),
      lines: const [
        TransferRraLegLine(
          itemId: 'line-1',
          variantId: 'vDst',
          qty: 5,
          name: 'Tea',
        ),
      ],
    ).toMap();

void main() {
  late _Capella capella;
  late MockSyncStrategy strategy;
  late InventoryRequest base;

  /// The transfer document's receiver fields, as the store would hold them.
  late Map<String, dynamic> doc;
  late List<Map<String, dynamic>> writes;
  late List<double> stockMoves;

  InventoryRequest current() =>
      InventoryRequest(
        id: base.id,
        mainBranchId: base.mainBranchId,
        subBranchId: base.subBranchId,
        branchId: base.branchId,
        status: (doc['status'] as String?) ?? base.status,
        receiptRequired: base.receiptRequired,
        transactionItems: base.transactionItems,
        destVariants: base.destVariants,
      )..readTransferFields({
        ...doc,
        'receiptRequired': base.receiptRequired,
        'destVariants': base.destVariants,
      });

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

    base = _request();
    doc = {};
    writes = [];
    stockMoves = [];
    when(
      () => capella.requests(requestId: any(named: 'requestId')),
    ).thenAnswer((_) async => [current()]);
    when(
      () => capella.stockRequestsForBranch(branchId: any(named: 'branchId')),
    ).thenAnswer((_) async => [current()]);
    when(
      () => capella.updateStockRequestFields(
        requestId: any(named: 'requestId'),
        fields: any(named: 'fields'),
      ),
    ).thenAnswer((inv) async {
      final fields = Map<String, dynamic>.from(
        inv.namedArguments[#fields] as Map,
      );
      writes.add(fields);
      doc.addAll(fields);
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
    ).thenAnswer((inv) async {
      final qty = inv.namedArguments[#currentStock] as double?;
      if (inv.namedArguments[#appending] == true && qty != null) {
        stockMoves.add(qty);
      }
    });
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

  List<TransferReceiptClaim> claims() =>
      TransferReceiptClaim.parseDocument(doc);

  group('applyDestinationStockDelta', () {
    void failValueRefresh() {
      when(
        () => capella.updateStock(
          stockId: any(named: 'stockId'),
          currentStock: any(named: 'currentStock'),
          appending: any(named: 'appending'),
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: any(named: 'ebmSynced'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((inv) async {
        final qty = inv.namedArguments[#currentStock] as double?;
        if (inv.namedArguments[#appending] == true && qty != null) {
          stockMoves.add(qty);
          return;
        }
        throw StateError('value refresh failed');
      });
    }

    Matcher failedWith(String message) =>
        throwsA(isA<StateError>().having((e) => e.message, 'message', message));

    test(
      'a failed onApplied stays the error when the refresh fails too',
      () async {
        failValueRefresh();
        await expectLater(
          applyDestinationStockDelta(
            destVariant: _dst(),
            destinationBranchId: 'B',
            approvedQuantity: 2,
            onApplied: (_) async => throw StateError('credit save failed'),
          ),
          failedWith('credit save failed'),
        );
      },
    );

    test('with onApplied fine, a failed refresh is the error', () async {
      failValueRefresh();
      await expectLater(
        applyDestinationStockDelta(
          destVariant: _dst(),
          destinationBranchId: 'B',
          approvedQuantity: 2,
          onApplied: (_) async {},
        ),
        failedWith('value refresh failed'),
      );
      expect(stockMoves, [2], reason: 'the units still went in');
    });

    test('a failed onApplied still refreshes the value', () async {
      await expectLater(
        applyDestinationStockDelta(
          destVariant: _dst(),
          destinationBranchId: 'B',
          approvedQuantity: 2,
          onApplied: (_) async => throw StateError('credit save failed'),
        ),
        failedWith('credit save failed'),
      );
      verify(
        () => capella.updateStock(
          stockId: _dstStockId,
          value: any(named: 'value'),
        ),
      ).called(1);
    });
  });

  group('receiveTransfer', () {
    test('adds only what arrived; the rest is lost in transit', () async {
      final result = await _Receiver(capella).receiveTransfer(
        requestId: 'req-1',
        receivedByItemId: {'line-1': 4},
        userId: 'u1',
      );

      expect(result.receivedUnits, 4);
      expect(result.lostUnits, 1);
      expect(result.failedLines, 0);
      expect(result.fulfilled, isTrue);
      expect(result.rra.attempted, isFalse);

      // Claimed before any stock moves, in a field of its own.
      final first = writes.first;
      expect(first.keys.single, startsWith(TransferReceiptClaim.fieldPrefix));
      expect((first.values.single as Map)['credited'], isFalse);
      expect(stockMoves, [4]);
      final claim = claims().single;
      expect(claim.received, 4);
      expect(claim.lost, 1);
      expect(claim.credited, isTrue);
      expect(claim.device, 'me');
      expect(doc['receivedBy'], 'u1');
      expect(doc['status'], RequestStatus.fulfilled);
      expect(doc['customerReceivedOrder'], isTrue);
      expect(doc.containsKey('receipts'), isFalse);
    });

    test('a line left out counts as fully arrived; asks are clamped', () async {
      final result = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1', receivedByItemId: {'line-1': 50});
      expect(result.receivedUnits, 5);
      expect(result.lostUnits, 0);
    });

    test('nothing arrived: all lost, no stock moved', () async {
      final result = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1', receivedByItemId: {'line-1': 0});
      expect(result.receivedUnits, 0);
      expect(result.lostUnits, 5);
      expect(stockMoves, isEmpty);
      expect(claims().single.credited, isTrue, reason: 'nothing to add');
    });

    test('two Receives at once on one device credit once', () async {
      final receiver = _Receiver(capella);
      final results = await Future.wait([
        receiver.receiveTransfer(requestId: 'req-1'),
        receiver.receiveTransfer(requestId: 'req-1'),
      ]);

      expect(results.map((r) => r.receivedUnits), unorderedEquals([5, 0]));
      expect(stockMoves, [5]);
      expect(claims(), hasLength(1));
    });

    test('a second Receive later finds nothing left', () async {
      await _Receiver(capella).receiveTransfer(requestId: 'req-1');
      writes.clear();
      final again = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1');
      expect(again.didAnything, isFalse);
      expect(writes, isEmpty);
    });

    test('a request from before the receive step is never credited', () async {
      base = _request(receiptRequired: false);
      final result = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1');
      expect(result.didAnything, isFalse);
      expect(writes, isEmpty);
    });

    test('only part sent: received, but the request stays open', () async {
      base = _request(items: [_line(requested: 5, approved: 2)]);
      final result = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1');
      expect(result.receivedUnits, 2);
      expect(result.fulfilled, isFalse);
      expect(doc.containsKey('status'), isFalse);
    });

    test(
      'a line with no receiving item is voided, not left half-done',
      () async {
        base = _request(destVariants: const {});
        final result = await _Receiver(
          capella,
        ).receiveTransfer(requestId: 'req-1', receivedByItemId: {'line-1': 3});

        expect(result.receivedUnits, 0);
        expect(stockMoves, isEmpty);
        expect(claims().single.voided, isTrue);
        // Voided claims don't count, so the line is outstanding again.
        expect(
          transferOutstanding(current(), base.transactionItems!.single),
          5,
        );
      },
    );

    test('the claim is credited the moment the stock lands', () async {
      // Linking the variant fails after the units went in.
      when(
        () => capella.updateVariant(updatables: any(named: 'updatables')),
      ).thenThrow(StateError('variant write failed'));

      final result = await _Receiver(
        capella,
      ).receiveTransfer(requestId: 'req-1');

      expect(stockMoves, [5]);
      expect(result.receivedUnits, 5);
      final claim = claims().single;
      expect(claim.credited, isTrue);
      expect(claim.stockId, _dstStockId);
      expect(claim.linked, isFalse);

      // The sweep links it and never adds the units again.
      when(
        () => capella.updateVariant(updatables: any(named: 'updatables')),
      ).thenAnswer((_) async => 1);
      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, [5]);
      expect(claims().single.linked, isTrue);
    });

    test('the row leaving the list mid-receive still credits once', () async {
      final host = _WidgetHost(capella);
      // The claim write moves the transfer out of the list: its row unmounts.
      when(
        () => capella.updateStockRequestFields(
          requestId: any(named: 'requestId'),
          fields: any(named: 'fields'),
        ),
      ).thenAnswer((inv) async {
        final fields = Map<String, dynamic>.from(
          inv.namedArguments[#fields] as Map,
        );
        writes.add(fields);
        doc.addAll(fields);
        host.unmounted = true;
      });

      final result = await host.receiveTransfer(requestId: 'req-1');

      expect(host.unmounted, isTrue);
      expect(result.receivedUnits, 5);
      expect(result.failedLines, 0);
      expect(stockMoves, [5]);
      expect(claims().single.credited, isTrue);
      expect(doc['status'], RequestStatus.fulfilled);
    });

    test(
      'units in but the credited save failed: the sweep only saves it',
      () async {
        var failCreditedSave = true;
        when(
          () => capella.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          final fields = Map<String, dynamic>.from(
            inv.namedArguments[#fields] as Map,
          );
          final credits = fields.values.any(
            (v) => v is Map && v['credited'] == true,
          );
          if (credits && failCreditedSave) {
            failCreditedSave = false;
            throw StateError('save failed after the units landed');
          }
          writes.add(fields);
          doc.addAll(fields);
        });

        final result = await _Receiver(
          capella,
        ).receiveTransfer(requestId: 'req-1');
        expect(stockMoves, [5]);
        expect(result.receivedUnits, 5, reason: 'the units did land');
        expect(
          result.failedLines,
          1,
          reason: 'not done until the credited record is saved',
        );
        expect(claims().single.credited, isFalse, reason: 'the save failed');

        await _Receiver(capella).finishTransferReceipts(branchId: 'B');

        expect(stockMoves, [5], reason: 'never added a second time');
        expect(claims().single.credited, isTrue);
        expect(claims().single.stockId, _dstStockId);
      },
    );

    test('an unknown request is an error', () {
      when(
        () => capella.requests(requestId: any(named: 'requestId')),
      ).thenAnswer((_) async => []);
      expect(
        () => _Receiver(capella).receiveTransfer(requestId: 'nope'),
        throwsStateError,
      );
    });
  });

  group('finishTransferReceipts', () {
    test('a store that cannot be found never escapes the sweep', () async {
      // Orders starts the sweep unawaited from a build effect: a failed
      // lookup (no strategy registered yet) must be logged, not thrown.
      final sweeper = TransferReceiptSweeper(
        () => throw StateError('strategy not registered'),
      );
      await expectLater(
        sweeper.finishTransferReceipts(branchId: 'B'),
        completes,
      );
      expect(stockMoves, isEmpty);
    });

    test('a credit cut short is finished by the sweep, once', () async {
      // The app died after claiming: the claim is there, uncredited.
      doc['rc_c1'] = _claim(
        device: 'me',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10),
        credited: false,
      );

      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, [5]);
      expect(claims().single.credited, isTrue);

      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, [5], reason: 'already credited');
    });

    test('another device\'s claim is never touched', () async {
      doc['rc_c1'] = _claim(
        device: 'other',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10),
        credited: false,
      );
      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, isEmpty);
      expect(writes, isEmpty);
    });

    test(
      'two devices received the same units: the second takes its back',
      () async {
        // Out of sync, both phones received all 5. Once synced, the other
        // phone's claim is the earlier one.
        doc['rc_a'] = _claim(
          device: 'other',
          received: 5,
          at: DateTime.utc(2026, 12, 2, 10),
        );
        doc['rc_b'] = _claim(
          device: 'me',
          received: 5,
          at: DateTime.utc(2026, 12, 2, 10, 1),
        );
        expect(current().receipts['line-1']!.received, 10);

        await _Receiver(capella).finishTransferReceipts(branchId: 'B');

        expect(stockMoves, [-5]);
        final mine = claims().firstWhere((c) => c.device == 'me');
        expect(mine.voided, isTrue);
        expect(current().receipts['line-1']!.received, 5);
        expect(duplicateTransferClaims(current()), isEmpty);

        // The earlier phone keeps its claim and does nothing.
        stockMoves.clear();
        await _Receiver(
          capella,
          device: 'other',
        ).finishTransferReceipts(branchId: 'B');
        expect(stockMoves, isEmpty);
      },
    );

    test(
      'a landed claim whose save failed is taken back with its units',
      () async {
        // This phone's credited save fails after the units went in.
        var failCreditedSave = true;
        when(
          () => capella.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          final fields = Map<String, dynamic>.from(
            inv.namedArguments[#fields] as Map,
          );
          final credits = fields.values.any(
            (v) => v is Map && v['credited'] == true,
          );
          if (credits && failCreditedSave) {
            failCreditedSave = false;
            throw StateError('save failed after the units landed');
          }
          writes.add(fields);
          doc.addAll(fields);
        });
        await _Receiver(capella).receiveTransfer(requestId: 'req-1');
        expect(stockMoves, [5]);
        expect(claims().single.credited, isFalse);

        // Then another phone's earlier receive of the same units syncs in.
        doc['rc_a'] = _claim(
          device: 'other',
          received: 5,
          at: DateTime.utc(2020, 1, 1),
        );

        await _Receiver(capella).finishTransferReceipts(branchId: 'B');

        expect(stockMoves, [5, -5], reason: 'its units come out again');
        final mine = claims().firstWhere((c) => c.device == 'me');
        expect(mine.voided, isTrue);
        expect(current().receipts['line-1']!.received, 5);

        await _Receiver(capella).finishTransferReceipts(branchId: 'B');
        expect(stockMoves, [5, -5], reason: 'never taken back twice');
      },
    );

    test('a take-back is saved with its debit, so it never runs twice; '
        'its unposted 04 is trimmed once nobody is posting it', () async {
      doc['rc_a'] = _claim(
        device: 'other',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10),
      );
      doc['rc_b'] = _claim(
        device: 'me',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10, 1),
        batch: 'b1',
        stockId: 'sOld',
      );
      // Another sweep is posting this phone's 04 right now.
      doc['rraInLegs'] = [_inLeg('b1', status: TransferRraLeg.posting)];

      await _Receiver(capella).finishTransferReceipts(branchId: 'B');

      expect(stockMoves, [-5]);
      verify(
        () => capella.updateStock(
          stockId: 'sOld',
          currentStock: -5,
          appending: true,
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: false,
        ),
      ).called(1);
      var mine = claims().firstWhere((c) => c.device == 'me');
      expect(mine.voided, isTrue);
      expect(mine.rraSettled, isFalse, reason: 'its 04 is being posted');

      // Still being posted: nothing is taken back twice.
      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, [-5]);

      // The post failed: the line comes out of the 04 before it is re-sent.
      doc['rraInLegs'] = [_inLeg('b1', status: TransferRraLeg.failed)];
      await _Receiver(capella).finishTransferReceipts(branchId: 'B');
      expect(stockMoves, [-5]);
      mine = claims().firstWhere((c) => c.device == 'me');
      expect(mine.rraSettled, isTrue);
      final leg = current().rraInLegs.single;
      expect(leg.status, TransferRraLeg.dropped);
      expect(leg.lines, isEmpty);
    });

    test('a 04 already at RRA is left as it is (a 16 takes it back)', () async {
      doc['rc_a'] = _claim(
        device: 'other',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10),
      );
      doc['rc_b'] = _claim(
        device: 'me',
        received: 5,
        at: DateTime.utc(2026, 12, 2, 10, 1),
        batch: 'b1',
      );
      doc['rraInLegs'] = [_inLeg('b1', status: TransferRraLeg.synced)];

      await _Receiver(capella).finishTransferReceipts(branchId: 'B');

      expect(stockMoves, [-5]);
      final leg = current().rraInLegs.firstWhere((l) => l.id == 'in_b1');
      expect(leg.isSynced, isTrue);
      expect(leg.lines.single.qty, 5, reason: 'never trimmed once posted');
      // Off EBM in this harness, so the 16 is skipped and the claim settled.
      expect(claims().firstWhere((c) => c.device == 'me').rraSettled, isTrue);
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
          // The Sent column and the prefilled Arrived field.
          expect(find.text('5'), findsNWidgets(2));
          expect(_lost(tester), '0');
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
          expect(_lost(tester), '3');

          await tester.enterText(
            find.byKey(const ValueKey('arrived-line-1')),
            '99',
          );
          await tester.pump();
          expect(_lost(tester), '0');

          await tester.tap(find.byKey(const ValueKey('confirm-receipt')));
          await tester.pumpAndSettle();
        },
      );
      expect(arrived, {'line-1': 5}, reason: 'clamped to what was sent');
    });

    testWidgets('closing it returns nothing', (tester) async {
      final arrived = await open(
        tester,
        _request(),
        interact: () async {
          await tester.tap(find.byIcon(Icons.close_rounded));
          await tester.pumpAndSettle();
        },
      );
      expect(arrived, isNull);
    });
  });
}
