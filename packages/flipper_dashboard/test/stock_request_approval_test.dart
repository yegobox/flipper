import 'package:flipper_dashboard/stockApprovalMixin.dart';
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
        verify(
          () => capella.updateStockRequest(
            stockRequestId: 'req-1',
            updatedAt: any(named: 'updatedAt'),
            status: RequestStatus.approved,
            approvedBy: 'user-1',
            approvedAt: any(named: 'approvedAt'),
          ),
        ).called(1);
      },
    );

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
      verifyNever(
        () => capella.updateStockRequest(
          stockRequestId: any(named: 'stockRequestId'),
          status: any(named: 'status'),
        ),
      );
    });
  });
}
