import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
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

class _Approver with StockRequestApprovalLogic {}

/// Sender branch A holds 10; the request (from branch B) wants 5 and 3 of
/// them were sent by an earlier, partial approval.
const _srcStockId = 'sSrc';
const _dstStockId = 'sDst';

TransactionItem _line({int requested = 5, int approved = 3}) => TransactionItem(
  id: 'line-1',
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
  String status = RequestStatus.partiallyApproved,
  int approved = 3,
}) => InventoryRequest(
  id: 'req-1',
  mainBranchId: 'A',
  subBranchId: 'B',
  branchId: 'B',
  status: status,
  transactionItems: [_line(approved: approved)],
);

Variant _src() => Variant(
  id: 'vSrc',
  name: 'Tea',
  branchId: 'A',
  productId: 'p1',
  taxTyCd: 'B',
  retailPrice: 60,
  stockId: _srcStockId,
  stock: Stock(id: _srcStockId, branchId: 'A', currentStock: 10),
);

Variant _dst() => Variant(
  id: 'vDst',
  name: 'Tea',
  branchId: 'B',
  productId: 'p1',
  taxTyCd: 'D',
  retailPrice: 60,
  stockId: _dstStockId,
);

void main() {
  group('remainingToApprove', () {
    test('is what is left, never negative', () {
      expect(remainingToApprove(requested: 5, approved: 3), 2);
      expect(remainingToApprove(requested: 5, approved: 5), 0);
      expect(remainingToApprove(requested: 5, approved: 7), 0);
    });
  });

  group('isApprovableRequestStatus', () {
    test('open requests can still be approved', () {
      expect(isApprovableRequestStatus(null), isTrue);
      expect(isApprovableRequestStatus(RequestStatus.pending), isTrue);
      expect(isApprovableRequestStatus(RequestStatus.processing), isTrue);
      expect(
        isApprovableRequestStatus(RequestStatus.partiallyApproved),
        isTrue,
      );
    });

    test('handled requests cannot', () {
      for (final s in [
        RequestStatus.approved,
        RequestStatus.rejected,
        RequestStatus.voided,
        RequestStatus.fulfilled,
      ]) {
        expect(isApprovableRequestStatus(s), isFalse, reason: s);
      }
    });
  });

  group('approveRequest', () {
    late _Capella capella;
    late MockSyncStrategy strategy;
    late MockBox box;
    late InventoryRequest stored;
    late List<Map<String, dynamic>> fieldWrites;
    // Every request write in order: 'fields' or 'item'.
    late List<String> writeOrder;

    setUpAll(() {
      registerFallbackValue(<Variant>[]);
    });

    setUp(() async {
      await getIt.reset();
      capella = _Capella();
      strategy = MockSyncStrategy();
      box = MockBox();
      getIt.registerSingleton<LocalStorage>(box);
      getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
      getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
      when(() => strategy.getStrategy(any())).thenReturn(capella);
      when(() => strategy.current).thenReturn(capella);
      when(() => box.getUserId()).thenReturn('user-1');

      stored = _request();
      when(
        () => capella.requests(requestId: any(named: 'requestId')),
      ).thenAnswer((_) async => [stored]);
      when(
        () => capella.getVariant(id: 'vSrc'),
      ).thenAnswer((_) async => _src());
      when(
        () => capella.getVariant(id: 'vDst'),
      ).thenAnswer((_) async => _dst());
      when(
        () => capella.updateVariant(updatables: any(named: 'updatables')),
      ).thenAnswer((_) async => 1);
      when(
        () => capella.ebm(
          branchId: any(named: 'branchId'),
          fetchRemote: any(named: 'fetchRemote'),
        ),
      ).thenAnswer((_) async => null);
      when(
        () => capella.variantBranch(
          variantId: any(named: 'variantId'),
          destinationBranchId: any(named: 'destinationBranchId'),
        ),
      ).thenAnswer(
        (_) async => VariantBranch(
          variantId: 'vSrc',
          newVariantId: 'vDst',
          sourceBranchId: 'A',
          destinationBranchId: 'B',
        ),
      );
      when(() => capella.getStockById(id: _dstStockId)).thenAnswer(
        (_) async => Stock(id: _dstStockId, branchId: 'B', currentStock: 3),
      );
      when(() => capella.getStockById(id: _srcStockId)).thenAnswer(
        (_) async => Stock(id: _srcStockId, branchId: 'A', currentStock: 8),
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
        () => capella.updateStockRequestItem(
          requestId: any(named: 'requestId'),
          transactionItemId: any(named: 'transactionItemId'),
          quantityApproved: any(named: 'quantityApproved'),
          addQuantityApproved: any(named: 'addQuantityApproved'),
          quantityRequested: any(named: 'quantityRequested'),
          ignoreForReport: any(named: 'ignoreForReport'),
        ),
      ).thenAnswer((inv) async {
        writeOrder.add('item');
        final add = inv.namedArguments[#addQuantityApproved] as int?;
        if (add != null) {
          stored = _request(approved: 3 + add);
        }
      });
      when(
        () => capella.updateStockRequest(
          stockRequestId: any(named: 'stockRequestId'),
          updatedAt: any(named: 'updatedAt'),
          status: any(named: 'status'),
          approvedBy: any(named: 'approvedBy'),
          approvedAt: any(named: 'approvedAt'),
        ),
      ).thenAnswer((_) async {});
      fieldWrites = [];
      writeOrder = [];
      when(
        () => capella.updateStockRequestFields(
          requestId: any(named: 'requestId'),
          fields: any(named: 'fields'),
        ),
      ).thenAnswer((inv) async {
        writeOrder.add('fields');
        fieldWrites.add(
          Map<String, dynamic>.from(inv.namedArguments[#fields] as Map),
        );
      });
    });

    tearDown(() async => getIt.reset());

    Future<bool> run(WidgetTester tester, InventoryRequest request) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          home: Builder(
            builder: (c) {
              context = c;
              return const Scaffold();
            },
          ),
        ),
      );
      final done = _Approver().approveRequest(
        request: request,
        context: context,
        suppressCompletionSnackbars: true,
      );
      var result = false;
      var finished = false;
      done.then((v) {
        result = v;
        finished = true;
      });
      for (var i = 0; i < 40 && !finished; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finished, isTrue, reason: 'approveRequest never finished');
      return result;
    }

    testWidgets(
      'approving a partly approved request again moves only the rest',
      (tester) async {
        // The copy on screen is stale (approved 0); the stored one says 3.
        final ok = await run(tester, _request(approved: 0));
        expect(ok, isTrue);

        // Sender loses exactly the 2 still owed, not the full 5 again.
        verify(
          () => capella.updateStock(
            stockId: _srcStockId,
            currentStock: -2,
            appending: true,
            lastTouched: any(named: 'lastTouched'),
            ebmSynced: false,
          ),
        ).called(1);
        // The approved total is added to, never overwritten.
        verify(
          () => capella.updateStockRequestItem(
            requestId: 'req-1',
            transactionItemId: 'line-1',
            ignoreForReport: false,
            addQuantityApproved: 2,
          ),
        ).called(1);
        expect(
          fieldWrites.where((w) => w['status'] == RequestStatus.approved),
          hasLength(1),
        );
      },
    );

    testWidgets(
      'a new request sends the stock: sender down, receiver waits for Receive',
      (tester) async {
        stored = _request(status: RequestStatus.pending, approved: 0);

        final ok = await run(tester, stored);
        expect(ok, isTrue);

        // Two-step flow starts before any stock moves.
        expect(fieldWrites.first, {'receiptRequired': true});
        // Sender's 5 leave now.
        verify(
          () => capella.updateStock(
            stockId: _srcStockId,
            currentStock: -5,
            appending: true,
            lastTouched: any(named: 'lastTouched'),
            ebmSynced: false,
          ),
        ).called(1);
        // The receiver's stock is not touched at dispatch.
        verifyNever(() => capella.getStockById(id: _dstStockId));
        verifyNever(
          () => capella.updateStock(
            stockId: _dstStockId,
            currentStock: any(named: 'currentStock'),
            appending: any(named: 'appending'),
            lastTouched: any(named: 'lastTouched'),
            ebmSynced: any(named: 'ebmSynced'),
          ),
        );
        // Its variant is recorded so its device can receive.
        expect(
          fieldWrites.any((w) => w['destVariants']?['line-1'] == 'vDst'),
          isTrue,
        );
      },
    );

    testWidgets('an old half-approved request finishes the one-step way', (
      tester,
    ) async {
      // approved 3 and no receiptRequired: an older app already gave the
      // receiver those 3. The rest goes straight to the receiver too.
      final ok = await run(tester, _request(approved: 3));
      expect(ok, isTrue);

      expect(fieldWrites.any((w) => w.containsKey('receiptRequired')), isFalse);
      verify(
        () => capella.updateStock(
          stockId: _dstStockId,
          currentStock: 2,
          appending: true,
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: false,
        ),
      ).called(1);
    });

    testWidgets('lines are approved one at a time, never in parallel', (
      tester,
    ) async {
      // Each line rewrites the request's whole transactionItems array; two in
      // flight at once overwrite each other's quantityApproved.
      final twoLines = InventoryRequest(
        id: 'req-1',
        mainBranchId: 'A',
        subBranchId: 'B',
        branchId: 'B',
        status: RequestStatus.pending,
        transactionItems: [
          _line(requested: 1, approved: 0),
          TransactionItem(
            id: 'line-2',
            name: 'Tea 2',
            qty: 1,
            price: 60,
            discount: 0,
            prc: 60,
            ttCatCd: 'B',
            variantId: 'vSrc',
            quantityRequested: 1,
            quantityApproved: 0,
          ),
        ],
      );
      stored = twoLines;

      var inFlight = 0;
      var maxInFlight = 0;
      when(
        () => capella.updateStockRequestItem(
          requestId: any(named: 'requestId'),
          transactionItemId: any(named: 'transactionItemId'),
          quantityApproved: any(named: 'quantityApproved'),
          addQuantityApproved: any(named: 'addQuantityApproved'),
          quantityRequested: any(named: 'quantityRequested'),
          ignoreForReport: any(named: 'ignoreForReport'),
        ),
      ).thenAnswer((_) async {
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        inFlight--;
      });

      final ok = await run(tester, twoLines);
      expect(ok, isTrue);
      verify(
        () => capella.updateStockRequestItem(
          requestId: 'req-1',
          transactionItemId: any(named: 'transactionItemId'),
          ignoreForReport: false,
          addQuantityApproved: 1,
        ),
      ).called(2);
      expect(maxInFlight, 1);
    });

    Future<BuildContext> host(WidgetTester tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          home: Builder(
            builder: (c) {
              context = c;
              return const Scaffold();
            },
          ),
        ),
      );
      return context;
    }

    Future<List<bool>> settle(
      WidgetTester tester,
      List<Future<bool>> runs,
    ) async {
      final out = List<bool?>.filled(runs.length, null);
      for (var i = 0; i < runs.length; i++) {
        runs[i].then((v) => out[i] = v);
      }
      for (var i = 0; i < 60 && out.contains(null); i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(out.contains(null), isFalse, reason: 'an approval never finished');
      return out.cast<bool>();
    }

    testWidgets('two approvals of one request at once move stock once', (
      tester,
    ) async {
      final context = await host(tester);
      final approver = _Approver();
      final results = await settle(tester, [
        approver.approveRequest(
          request: _request(approved: 0),
          context: context,
          suppressCompletionSnackbars: true,
        ),
        approver.approveRequest(
          request: _request(approved: 0),
          context: context,
          suppressCompletionSnackbars: true,
        ),
      ]);

      expect(results, unorderedEquals([true, false]));
      verify(
        () => capella.updateStock(
          stockId: _srcStockId,
          currentStock: any(named: 'currentStock'),
          appending: true,
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: false,
        ),
      ).called(1);
    });

    testWidgets('bulk mode leaves short lines for later without a dialog', (
      tester,
    ) async {
      // Only 1 on hand for the 2 still owed.
      when(() => capella.getVariant(id: 'vSrc')).thenAnswer(
        (_) async =>
            _src()
              ..stock = Stock(id: _srcStockId, branchId: 'A', currentStock: 1),
      );
      final context = await host(tester);
      final report = ApprovalReport();
      final results = await settle(tester, [
        _Approver().approveRequest(
          request: _request(),
          context: context,
          suppressCompletionSnackbars: true,
          askForPartial: false,
          report: report,
        ),
      ]);

      expect(results.single, isTrue);
      expect(report.needsAttention, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      // The 1 on hand is still sent; only the other 1 waits.
      verify(
        () => capella.updateStock(
          stockId: _srcStockId,
          currentStock: -1,
          appending: true,
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: false,
        ),
      ).called(1);
      verify(
        () => capella.updateStockRequestItem(
          requestId: 'req-1',
          transactionItemId: 'line-1',
          ignoreForReport: false,
          addQuantityApproved: 1,
        ),
      ).called(1);
      expect(
        fieldWrites.where(
          (w) => w['status'] == RequestStatus.partiallyApproved,
        ),
        hasLength(1),
      );
    });

    testWidgets('bulk mode: no stock at all is attention, not failure', (
      tester,
    ) async {
      when(() => capella.getVariant(id: 'vSrc')).thenAnswer(
        (_) async =>
            _src()
              ..stock = Stock(id: _srcStockId, branchId: 'A', currentStock: 0),
      );
      // Nothing sent yet and nothing on hand: nothing can move.
      stored = _request(status: RequestStatus.pending, approved: 0);
      final context = await host(tester);
      final report = ApprovalReport();
      final results = await settle(tester, [
        _Approver().approveRequest(
          request: stored,
          context: context,
          suppressCompletionSnackbars: true,
          askForPartial: false,
          report: report,
        ),
      ]);
      expect(results.single, isFalse);
      expect(report.needsAttention, isTrue);
    });

    testWidgets('a request another device already approved moves nothing', (
      tester,
    ) async {
      stored = _request(status: RequestStatus.approved, approved: 5);

      final ok = await run(tester, _request(status: RequestStatus.pending));
      expect(ok, isFalse);

      verifyNever(
        () => capella.updateStock(
          stockId: any(named: 'stockId'),
          currentStock: any(named: 'currentStock'),
          appending: any(named: 'appending'),
          lastTouched: any(named: 'lastTouched'),
          ebmSynced: any(named: 'ebmSynced'),
        ),
      );
      expect(fieldWrites.where((w) => w.containsKey('status')), isEmpty);
    });

    group('with a driver', () {
      const driver = TransferDriver(userId: 'drv-1', name: 'Jean');
      final earlier = DateTime.utc(2026, 11, 30, 8);

      void noStock() {
        when(() => capella.getVariant(id: 'vSrc')).thenAnswer(
          (_) async => _src()
            ..stock = Stock(id: _srcStockId, branchId: 'A', currentStock: 0),
        );
      }

      Future<bool> approveWith(WidgetTester tester) async {
        final context = await host(tester);
        final results = await settle(tester, [
          _Approver().approveRequest(
            request: stored,
            context: context,
            suppressCompletionSnackbars: true,
            askForPartial: false,
            driver: driver,
          ),
        ]);
        return results.single;
      }

      testWidgets(
        'lands with receiptRequired, before any line is sent, in one write',
        (tester) async {
          stored = _request(status: RequestStatus.pending, approved: 0);

          expect(await approveWith(tester), isTrue);

          // Receiving needs this driver's handover from the first unit sent:
          // no line's quantityApproved lands before the driver does.
          expect(writeOrder.first, 'fields');
          expect(writeOrder, contains('item'));
          final first = fieldWrites.first;
          expect(first['receiptRequired'], isTrue);
          expect(first['driverUserId'], 'drv-1');
          expect(first['driverName'], 'Jean');
          expect(first['driverAssignedAt'], isA<String>());
          expect(first['handoverSecret'], isNotEmpty);
          // Written once: approval does not assign it again.
          expect(
            fieldWrites.where((w) => w.containsKey('driverUserId')),
            hasLength(1),
          );
        },
      );

      testWidgets('a two-step request already flagged still gets it first', (
        tester,
      ) async {
        stored = _request(status: RequestStatus.pending, approved: 0)
          ..receiptRequired = true;

        expect(await approveWith(tester), isTrue);

        expect(writeOrder.first, 'fields');
        expect(fieldWrites.first.containsKey('receiptRequired'), isFalse);
        expect(fieldWrites.first['driverUserId'], 'drv-1');
      });

      testWidgets('a run that sends nothing puts the earlier driver back', (
        tester,
      ) async {
        noStock();
        stored = _request(status: RequestStatus.pending, approved: 0)
          ..receiptRequired = true
          ..driverUserId = 'drv-0'
          ..driverName = 'Ann'
          ..driverAssignedAt = earlier
          ..handoverSecret = 's0';

        expect(await approveWith(tester), isFalse);

        expect(fieldWrites.first['driverUserId'], 'drv-1');
        expect(fieldWrites.last, {
          'driverUserId': 'drv-0',
          'driverName': 'Ann',
          'driverAssignedAt': earlier.toIso8601String(),
          'handoverSecret': 's0',
        });
        expect(writeOrder, isNot(contains('item')));
      });

      testWidgets('a run that sends nothing clears a first driver', (
        tester,
      ) async {
        noStock();
        stored = _request(status: RequestStatus.pending, approved: 0);

        expect(await approveWith(tester), isFalse);

        expect(fieldWrites.last, {
          'driverUserId': null,
          'driverName': null,
          'driverAssignedAt': null,
          'handoverSecret': null,
        });
      });

      testWidgets('a failed undo is logged, not thrown', (tester) async {
        noStock();
        stored = _request(status: RequestStatus.pending, approved: 0);
        when(
          () => capella.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          final fields = inv.namedArguments[#fields] as Map;
          if (fields.containsKey('driverUserId') &&
              fields['driverUserId'] == null) {
            throw StateError('offline');
          }
        });

        expect(await approveWith(tester), isFalse);
      });

      testWidgets('a one-step request never gets a driver', (tester) async {
        // approved 3 and no receiptRequired: the old one-step flow.
        stored = _request(approved: 3);

        expect(await approveWith(tester), isTrue);

        expect(fieldWrites.any((w) => w.containsKey('driverUserId')), isFalse);
      });
    });
  });
}
