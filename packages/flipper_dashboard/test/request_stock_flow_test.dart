import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_view.dart';
import 'package:flipper_dashboard/features/incoming_orders/request_stock/request_stock_draft.dart';
import 'package:flipper_dashboard/features/incoming_orders/request_stock/request_stock_flow.dart';
import 'package:flipper_dashboard/ordering/ordering_state.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/selection_provider.dart';
import 'package:flipper_models/states/productListProvider.dart'
    show productFromSupplier;
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _Capella extends Mock implements DatabaseSyncInterface {}

Variant _variant(
  String id,
  String name, {
  double? supply,
  double retail = 1000,
  double? onHand,
}) => Variant(
  id: id,
  name: name,
  branchId: 'B',
  supplyPrice: supply,
  retailPrice: retail,
  stock: onHand == null
      ? null
      : Stock(id: 's-$id', branchId: 'B', currentStock: onHand),
);

void main() {
  final l10n = FlipperL10n.current;
  late _Capella capella;

  setUpAll(() => registerFallbackValue(<TransactionItem>[]));

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    final strategy = MockSyncStrategy();
    final box = MockBox();
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.getBranchId()).thenReturn('A');
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    when(() => strategy.current).thenReturn(capella);
    when(
      () => capella.createStockRequest(
        any(),
        mainBranchId: any(named: 'mainBranchId'),
        subBranchId: any(named: 'subBranchId'),
        mainBranchName: any(named: 'mainBranchName'),
        subBranchName: any(named: 'subBranchName'),
        orderNote: any(named: 'orderNote'),
        requestId: any(named: 'requestId'),
      ),
    ).thenAnswer((_) async => 'req-new');
  });

  tearDown(() async => getIt.reset());

  group('RequestStockDraft', () {
    test('adds, changes and drops lines; counts lines and units', () {
      final d = RequestStockDraft();
      final milk = _variant('v1', 'Milk');
      d.set(milk, 2);
      d.set(_variant('v2', 'Bread'), 3);
      d.set(milk, 5);
      expect(d.lineCount, 2);
      expect(d.unitCount, 8);
      expect(d.qtyOf('v1'), 5);
      d.set(milk, 0);
      expect(d.qtyOf('v1'), 0);
      expect(d.lines.single.variant.id, 'v2');
    });

    test('lines name the supplier variant and ask, approving nothing', () {
      final d = RequestStockDraft()
        ..set(_variant('v1', 'Milk', supply: 700), 4)
        ..set(_variant('v2', 'Bread', supply: 0, retail: 1200), 1);
      var n = 0;
      final items = d.toTransactionItems(newId: () => 'line-${n++}');
      expect(items.map((i) => i.id), ['line-0', 'line-1']);
      expect(items.first.variantId, 'v1');
      expect(items.first.qty, 4);
      expect(items.first.quantityRequested, 4);
      expect(items.first.quantityApproved, 0);
      expect(items.first.price, 700);
      // No supply price: the retail one.
      expect(items.last.price, 1200);
    });

    test('send asks the supplier for this branch, note trimmed', () async {
      final d = RequestStockDraft()..set(_variant('v1', 'Milk'), 2);
      final id = await d.send(
        store: capella,
        supplierBranchId: 'B',
        requesterBranchId: 'A',
        note: '  before noon  ',
      );
      expect(id, 'req-new');
      final call = verify(
        () => capella.createStockRequest(
          captureAny(),
          mainBranchId: 'B',
          subBranchId: 'A',
          mainBranchName: null,
          subBranchName: null,
          orderNote: 'before noon',
          requestId: any(named: 'requestId'),
        ),
      )..called(1);
      final items = call.captured.single as List<TransactionItem>;
      expect(items.single.variantId, 'v1');
    });

    test('send refuses an empty request and asking itself', () async {
      await expectLater(
        RequestStockDraft().send(
          store: capella,
          supplierBranchId: 'B',
          requesterBranchId: 'A',
        ),
        throwsStateError,
      );
      final d = RequestStockDraft()..set(_variant('v1', 'Milk'), 1);
      await expectLater(
        d.send(store: capella, supplierBranchId: 'A', requesterBranchId: 'A'),
        throwsStateError,
      );
    });

    test('a double tap sends one request', () async {
      final d = RequestStockDraft()..set(_variant('v1', 'Milk'), 2);
      Future<String> send() =>
          d.send(store: capella, supplierBranchId: 'B', requesterBranchId: 'A');

      final ids = await Future.wait([send(), send()]);
      expect(ids, ['req-new', 'req-new']);
      expect(await send(), 'req-new', reason: 'already sent');
      verify(
        () => capella.createStockRequest(
          any(),
          mainBranchId: 'B',
          subBranchId: 'A',
          orderNote: any(named: 'orderNote'),
          requestId: any(named: 'requestId'),
        ),
      ).called(1);
    });

    test('a failed send can be tried again, as the same request', () async {
      var calls = 0;
      final ids = <String?>[];
      when(
        () => capella.createStockRequest(
          any(),
          mainBranchId: any(named: 'mainBranchId'),
          subBranchId: any(named: 'subBranchId'),
          mainBranchName: any(named: 'mainBranchName'),
          subBranchName: any(named: 'subBranchName'),
          orderNote: any(named: 'orderNote'),
          requestId: any(named: 'requestId'),
        ),
      ).thenAnswer((inv) async {
        ids.add(inv.namedArguments[#requestId] as String?);
        if (calls++ == 0) throw StateError('offline');
        return 'req-2';
      });
      final d = RequestStockDraft()..set(_variant('v1', 'Milk'), 2);
      Future<String> send() =>
          d.send(store: capella, supplierBranchId: 'B', requesterBranchId: 'A');

      await expectLater(send(), throwsStateError);
      expect(await send(), 'req-2');
      expect(calls, 2);
      // The retry upserts the first try's request if that one did land.
      expect(ids, [d.requestId, d.requestId]);
      expect(RequestStockDraft().requestId, isNot(d.requestId));
    });

    test('a line asks for at most kMaxRequestQty', () {
      final d = RequestStockDraft()..set(_variant('v1', 'Milk'), 5000000);
      expect(d.qtyOf('v1'), kMaxRequestQty);
    });
  });

  group('flow', () {
    final remera = Branch(id: 'B', name: 'Remera', businessId: 'biz');
    final catalogue = [
      _variant('v1', 'Inyange Milk 1L', onHand: 24),
      _variant('v2', 'Bread', onHand: 0),
    ];

    Future<void> pumpLauncher(
      WidgetTester tester, {
      required void Function(bool) onDone,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderingSupplierOptionsProvider.overrideWith(
              (ref) async =>
                  SupplierOptions(frequent: const [], others: [remera]),
            ),
            productFromSupplier.overrideWith(
              (ref, params) async => params.searchString.isEmpty
                  ? catalogue
                  : catalogue
                        .where(
                          (v) => v.name.toLowerCase().contains(
                            params.searchString.toLowerCase(),
                          ),
                        )
                        .toList(),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () async =>
                        onDone(await openRequestStock(context)),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('branch, items, review, send, then back where it started', (
      tester,
    ) async {
      bool? sent;
      await pumpLauncher(tester, onDone: (v) => sent = v);

      expect(find.text(l10n.requestStockFromTitle), findsOneWidget);
      await tester.tap(find.text('Remera'));
      await tester.pumpAndSettle();

      // The supplier's stock on hand, and none flagged.
      expect(find.text(l10n.inStockCount('24')), findsOneWidget);
      expect(find.text(l10n.requestStockNoneInStock), findsOneWidget);
      // Nothing picked: nothing to review.
      await tester.tap(find.text(l10n.requestStockReview));
      await tester.pumpAndSettle();
      expect(find.text(l10n.requestStockStep(2)), findsOneWidget);

      await tester.tap(find.text(l10n.requestStockAdd).first);
      await tester.pump();
      // The milk row's + (Bread's Add comes after it).
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('qty-Inyange Milk 1L')))
            .data,
        '2',
      );
      expect(find.text(l10n.deliveryItemsSummary(1, 2)), findsOneWidget);

      await tester.tap(find.text(l10n.requestStockReview));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'For the weekend');
      await tester.tap(find.text(l10n.requestStockSend));
      await tester.pumpAndSettle();

      final call = verify(
        () => capella.createStockRequest(
          captureAny(),
          mainBranchId: 'B',
          // The draft names only the supplier it picked; the requester's own
          // name is looked up inside createStockRequest.
          mainBranchName: 'Remera',
          subBranchName: null,
          subBranchId: 'A',
          orderNote: 'For the weekend',
          requestId: any(named: 'requestId'),
        ),
      )..called(1);
      final items = call.captured.single as List<TransactionItem>;
      expect(items.single.quantityRequested, 2);

      expect(find.text(l10n.requestStockSent('Remera')), findsOneWidget);
      expect(sent, isTrue);
      await tester.tap(find.text(l10n.done));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('leaving with products picked asks first', (tester) async {
      await pumpLauncher(tester, onDone: (_) {});
      await tester.tap(find.text('Remera'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.requestStockAdd).first);
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text(l10n.requestStockDiscard), findsOneWidget);
      await tester.tap(find.text(l10n.requestStockKeep));
      await tester.pumpAndSettle();
      expect(find.text(l10n.receiveFrom('Remera')), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.requestStockDiscardYes));
      await tester.pumpAndSettle();
      expect(find.text(l10n.requestStockFromTitle), findsOneWidget);
      verifyNever(
        () => capella.createStockRequest(
          any(),
          mainBranchId: any(named: 'mainBranchId'),
          subBranchId: any(named: 'subBranchId'),
          mainBranchName: any(named: 'mainBranchName'),
          subBranchName: any(named: 'subBranchName'),
          orderNote: any(named: 'orderNote'),
          requestId: any(named: 'requestId'),
        ),
      );
    });

    testWidgets('a failed send stays on review and says so', (tester) async {
      when(
        () => capella.createStockRequest(
          any(),
          mainBranchId: any(named: 'mainBranchId'),
          subBranchId: any(named: 'subBranchId'),
          mainBranchName: any(named: 'mainBranchName'),
          subBranchName: any(named: 'subBranchName'),
          orderNote: any(named: 'orderNote'),
          requestId: any(named: 'requestId'),
        ),
      ).thenThrow(Exception('offline'));
      bool? sent;
      await pumpLauncher(tester, onDone: (v) => sent = v);
      await tester.tap(find.text('Remera'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.requestStockAdd).first);
      await tester.pump();
      await tester.tap(find.text(l10n.requestStockReview));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.requestStockSend));
      await tester.pumpAndSettle();

      expect(find.text(l10n.requestStockFailed), findsOneWidget);
      expect(find.text(l10n.requestStockSend), findsOneWidget);
      expect(sent, isNull);
    });
  });

  testWidgets('the inbox offers Request stock, not while selecting', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    var opened = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: OrdersInboxView(
              tab: OrdersInboxTab.needsYou,
              onTab: (_) {},
              shopAvailable: false,
              newOnline: 0,
              buckets: const AsyncValue.data(OrdersInboxBuckets()),
              branchAsync: AsyncValue.data(
                Branch(id: 'A', name: 'Kimironko', businessId: 'biz'),
              ),
              onLoadMore: () {},
              onRefresh: () {},
              onRetryBranch: () {},
              onRequestStock: () => opened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.requestStockAction));
    expect(opened, 1);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(OrdersInboxView)),
    );
    container.read(selectionProvider.notifier).toggle('req-1');
    await tester.pump();
    expect(find.text(l10n.requestStockAction), findsNothing);
    container.read(selectionProvider.notifier).deselectAll();
    await tester.pumpAndSettle();
  });
}
