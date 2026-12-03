import 'dart:async';

import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_detail.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_host.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_view.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/action_row.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/selection_provider.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _Capella extends Mock implements DatabaseSyncInterface {}

TransactionItem _line({int requested = 5, int? approved}) => TransactionItem(
  id: 'line-1',
  name: 'Inyange Milk 1L',
  qty: requested,
  price: 900,
  discount: 0,
  prc: 900,
  ttCatCd: 'B',
  variantId: 'vSrc',
  quantityRequested: requested,
  quantityApproved: approved,
);

final _now = DateTime.now();

/// Asked by Remera (B) of Kimironko (A), waiting for approval.
InventoryRequest _pending({String status = RequestStatus.pending}) =>
    InventoryRequest(
      id: 'req-pending-0001',
      mainBranchId: 'A',
      subBranchId: 'B',
      branchId: 'B',
      status: status,
      createdAt: _now,
      transactionItems: [_line()],
    );

/// Sent by Kimironko, not yet received at Remera.
InventoryRequest _inTransit({DateTime? createdAt}) => InventoryRequest(
  id: 'req-transit-0002',
  mainBranchId: 'A',
  subBranchId: 'B',
  branchId: 'B',
  status: RequestStatus.approved,
  receiptRequired: true,
  createdAt: createdAt ?? _now.subtract(const Duration(days: 1)),
  transactionItems: [_line(approved: 5)],
  destVariants: const {'line-1': 'vDst'},
);

void main() {
  late _Capella capella;

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    final strategy = MockSyncStrategy();
    final box = MockBox();
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.getUserId()).thenReturn('user-1');
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    when(() => strategy.current).thenReturn(capella);
    when(
      () => capella.activeBranchStream(branchId: any(named: 'branchId')),
    ).thenAnswer((inv) {
      final id = inv.namedArguments[#branchId] as String;
      return Stream.value(
        Branch(
          id: id,
          name: id == 'A' ? 'Kimironko' : 'Remera',
          businessId: 'biz',
        ),
      );
    });
  });

  tearDown(() async => getIt.reset());

  final l10n = FlipperL10n.current;
  final remera = Branch(id: 'B', name: 'Remera', businessId: 'biz');
  final kimironko = Branch(id: 'A', name: 'Kimironko', businessId: 'biz');

  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
  }

  Widget app({
    required OrdersInboxBuckets buckets,
    required List<InventoryRequest> requests,
    required Branch active,
    OrdersInboxTab tab = OrdersInboxTab.needsYou,
    Stream<InventoryRequest?>? live,
    ValueChanged<OrdersInboxTab>? onTab,
  }) {
    return ProviderScope(
      overrides: [
        sideMenuShowIncomingOrdersProvider.overrideWithValue(true),
        transferBranchNameProvider.overrideWith(
          (ref, id) => id == 'A' ? 'Kimironko' : 'Remera',
        ),
        stockRequestLiveProvider.overrideWith(
          (ref, id) =>
              live ?? Stream.value(requests.firstWhere((r) => r.id == id)),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(
          body: OrdersInboxView(
            tab: tab,
            onTab: onTab ?? (_) {},
            shopAvailable: false,
            newOnline: 0,
            buckets: AsyncValue.data(buckets),
            branchAsync: AsyncValue.data(active),
            onLoadMore: () {},
            onRefresh: () {},
            onRetryBranch: () {},
          ),
        ),
      ),
    );
  }

  group('voidSmsRequesterBranchId', () {
    test('the requester, from the document even without a resolved branch', () {
      // The live detail page's document has no `branch`; Void threw on
      // `branch!` and the requester never got the SMS.
      expect(_pending().branch, isNull);
      expect(voidSmsRequesterBranchId(_pending()), 'B');
      expect(
        voidSmsRequesterBranchId(
          InventoryRequest(
            id: 'r',
            branchId: 'A',
            mainBranchId: 'A',
            branch: Branch(id: 'B2', name: 'Remera', businessId: 'biz'),
          ),
        ),
        'B2',
      );
      expect(
        voidSmsRequesterBranchId(
          InventoryRequest(id: 'r', branchId: 'A', subBranchId: ''),
        ),
        isNull,
      );
    });
  });

  group('ordersNextStep', () {
    test('the sender approves; the requester receives what is on its way', () {
      expect(
        ordersNextStep(l10n, _pending(), isIncoming: true),
        l10n.incomingOrdersApprove,
      );
      expect(ordersNextStep(l10n, _inTransit(), isIncoming: true), isNull);
      expect(
        ordersNextStep(l10n, _inTransit(), isIncoming: false),
        l10n.transferReceive,
      );
      expect(ordersNextStep(l10n, _pending(), isIncoming: false), isNull);
    });

    test('size counts what was approved once anything was', () {
      expect(ordersInboxSize(_pending()), (1, 5));
      final partial = InventoryRequest(
        id: 'req-partial',
        mainBranchId: 'A',
        subBranchId: 'B',
        branchId: 'B',
        status: RequestStatus.partiallyApproved,
        transactionItems: [_line(requested: 5, approved: 3)],
      );
      expect(ordersInboxSize(partial), (1, 3));
    });
  });

  /// Remera (B) asked Nyamata (C) for stock; Nyamata sent it.
  InventoryRequest arriving({DateTime? createdAt}) => InventoryRequest(
    id: 'req-arriving-0003',
    mainBranchId: 'C',
    subBranchId: 'A',
    branchId: 'A',
    status: RequestStatus.approved,
    receiptRequired: true,
    createdAt: createdAt ?? _now,
    transactionItems: [_line(approved: 5)],
    destVariants: const {'line-1': 'vDst'},
  );

  group('sortOrdersInbox', () {
    test('the sender approves; the requester receives; the rest waits', () {
      // Kimironko: asked by Remera, and sent something still on the road.
      final sender = sortOrdersInbox(
        incomingOpen: [_pending()],
        incomingInTransit: [_inTransit()],
        outgoingOpen: const [],
      );
      expect(sender.toApprove.map((e) => e.request.id), ['req-pending-0001']);
      expect(sender.toApprove.single.isIncoming, isTrue);
      expect(sender.waiting.map((e) => e.request.id), ['req-transit-0002']);
      expect(sender.toReceive, isEmpty);
      expect(sender.needsYouCount, 1);

      // Remera: its own two requests, one on the way.
      final requester = sortOrdersInbox(
        incomingOpen: const [],
        incomingInTransit: const [],
        outgoingOpen: [_pending(), _inTransit()],
      );
      expect(requester.toReceive.map((e) => e.request.id), [
        'req-transit-0002',
      ]);
      expect(requester.toReceive.single.isIncoming, isFalse);
      expect(requester.waiting.map((e) => e.request.id), ['req-pending-0001']);
    });

    test('partly sent and on the road is listed once, to approve', () {
      final partial = InventoryRequest(
        id: 'req-partial',
        mainBranchId: 'A',
        subBranchId: 'B',
        branchId: 'B',
        status: RequestStatus.partiallyApproved,
        receiptRequired: true,
        transactionItems: [_line(requested: 5, approved: 3)],
      );
      final b = sortOrdersInbox(
        incomingOpen: [partial],
        incomingInTransit: [partial],
        outgoingOpen: const [],
      );
      expect(b.toApprove, hasLength(1));
      expect(b.waiting, isEmpty);
    });

    test('done is what is closed, newest first, never an open request', () {
      InventoryRequest closed(String id, String status, int daysAgo) =>
          InventoryRequest(
            id: id,
            mainBranchId: 'A',
            subBranchId: 'B',
            branchId: 'B',
            status: status,
            createdAt: _now.subtract(Duration(days: daysAgo)),
            transactionItems: [_line(approved: 5)],
          );
      final b = sortOrdersInbox(
        incomingOpen: [_pending()],
        incomingInTransit: const [],
        outgoingOpen: const [],
        incomingAll: [
          _pending(),
          closed('old', RequestStatus.fulfilled, 3),
          _inTransit(),
        ],
        outgoingAll: [closed('new', RequestStatus.rejected, 1)],
      );
      expect(b.done.map((e) => e.request.id), ['new', 'old']);
      expect(b.done.first.isIncoming, isFalse);
    });

    test('combine: loading until every list is in, then the buckets', () {
      expect(
        combineOrdersInbox([
          AsyncValue.data([_pending()]),
          const AsyncValue.loading(),
          const AsyncValue.data([]),
        ]).isLoading,
        isTrue,
      );
      expect(
        combineOrdersInbox([
          AsyncValue.data([_pending()]),
          AsyncValue.error(StateError('x'), StackTrace.empty),
          const AsyncValue.data([]),
        ]).hasError,
        isTrue,
      );
      final data = combineOrdersInbox([
        AsyncValue.data([_pending()]),
        const AsyncValue.data([]),
        const AsyncValue.data([]),
      ]);
      expect(data.value!.toApprove, hasLength(1));
    });
  });

  test('in production is still this branch\'s to approve', () {
    final producing = _pending(status: RequestStatus.processing);
    expect(
      ordersNextStep(l10n, producing, isIncoming: true),
      l10n.incomingOrdersApprove,
    );
    final b = sortOrdersInbox(
      incomingOpen: [producing],
      incomingInTransit: const [],
      outgoingOpen: const [],
    );
    expect(b.toApprove, hasLength(1));
    expect(b.waiting, isEmpty);
  });

  group('in production', () {
    final producing = _pending(status: RequestStatus.processing);

    Future<void> pumpRow(WidgetTester tester) async {
      phone(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sideMenuShowIncomingOrdersProvider.overrideWithValue(true),
          ],
          child: MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: Scaffold(
              body: ActionRow(request: producing, phoneFooter: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    bool enabled(WidgetTester tester, String label) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (w) => w is ButtonStyleButton || w is InkWell,
        ),
      );
      final w = tester.widget(button.first);
      return w is ButtonStyleButton
          ? w.onPressed != null
          : (w as InkWell).onTap != null;
    }

    testWidgets('Approve stays open next to Finish production', (tester) async {
      await pumpRow(tester);
      expect(find.text(l10n.incomingOrdersFinishProduction), findsOneWidget);
      expect(find.text(l10n.incomingOrdersInProduction), findsNothing);
      expect(enabled(tester, l10n.incomingOrdersApprove), isTrue);
    });

    testWidgets('Finish production says done only once it reads back', (
      tester,
    ) async {
      when(
        () => capella.updateStockRequest(
          stockRequestId: any(named: 'stockRequestId'),
          status: any(named: 'status'),
        ),
      ).thenAnswer((_) async {});
      // The write did not land: still in production.
      when(
        () => capella.requests(requestId: any(named: 'requestId')),
      ).thenAnswer((_) async => [producing]);
      await pumpRow(tester);
      await tester.tap(find.text(l10n.incomingOrdersFinishProduction));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.incomingOrdersFinishProductionFailed),
        findsOneWidget,
      );
      expect(find.text(l10n.incomingOrdersProductionFinished), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 5));

      when(
        () => capella.requests(requestId: any(named: 'requestId')),
      ).thenAnswer((_) async => [_pending()]);
      await tester.tap(find.text(l10n.incomingOrdersFinishProduction));
      await tester.pumpAndSettle();
      expect(find.text(l10n.incomingOrdersProductionFinished), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });
  });

  testWidgets('Needs you: approve and receive, each with its next step', (
    tester,
  ) async {
    phone(tester);
    final buckets = sortOrdersInbox(
      incomingOpen: [_pending()],
      incomingInTransit: const [],
      outgoingOpen: [arriving()],
    );
    await tester.pumpWidget(
      app(
        buckets: buckets,
        requests: [_pending(), arriving()],
        active: kimironko,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(l10n.ordersToApprove.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.ordersToReceive.toUpperCase()), findsOneWidget);
    // Each row says which way the stock goes.
    expect(find.text(l10n.ordersToBranch('Remera')), findsOneWidget);
    expect(find.text(l10n.receiveFrom('Remera')), findsOneWidget);
    expect(find.text(l10n.incomingOrdersApprove), findsOneWidget);
    expect(find.text(l10n.transferReceive), findsOneWidget);
    // To approve sits above To receive.
    expect(
      tester.getTopLeft(find.text(l10n.ordersToApprove.toUpperCase())).dy,
      lessThan(
        tester.getTopLeft(find.text(l10n.ordersToReceive.toUpperCase())).dy,
      ),
    );
  });

  testWidgets('nothing to do says so; the tabs switch', (tester) async {
    phone(tester);
    OrdersInboxTab? picked;
    await tester.pumpWidget(
      app(
        buckets: const OrdersInboxBuckets(),
        requests: const [],
        active: kimironko,
        onTab: (t) => picked = t,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(l10n.ordersAllCaughtUp), findsOneWidget);
    await tester.tap(find.text(l10n.ordersTabWaiting));
    expect(picked, OrdersInboxTab.waiting);
    await tester.tap(find.text(l10n.ordersTabDone));
    expect(picked, OrdersInboxTab.done);
  });

  testWidgets('Waiting lists by day, with no next step', (tester) async {
    phone(tester);
    await tester.pumpWidget(
      app(
        tab: OrdersInboxTab.waiting,
        buckets: sortOrdersInbox(
          incomingOpen: const [],
          incomingInTransit: [_inTransit()],
          outgoingOpen: const [],
        ),
        requests: [_inTransit()],
        active: kimironko,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(l10n.smsReviewYesterday.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.ordersToBranch('Remera')), findsOneWidget);
    expect(find.text(l10n.incomingOrdersApprove), findsNothing);
  });

  testWidgets('a row opens the request with Receive pinned to the bottom', (
    tester,
  ) async {
    phone(tester);
    final request = _inTransit(createdAt: _now);
    final live = StreamController<InventoryRequest?>();
    addTearDown(live.close);
    await tester.pumpWidget(
      app(
        buckets: sortOrdersInbox(
          incomingOpen: const [],
          incomingInTransit: const [],
          outgoingOpen: [request],
        ),
        requests: [request],
        active: remera,
        live: live.stream,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.receiveFrom('Kimironko')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(OrdersInboxDetailScreen), findsOneWidget);
    expect(find.text(requestReference(request)), findsOneWidget);
    final receive = find.descendant(
      of: find.byType(OrdersInboxDetailScreen),
      matching: find.text(l10n.transferReceive),
    );
    expect(receive, findsOneWidget);
    // Pinned: inside the bottom third, whatever the list above holds.
    expect(tester.getCenter(receive).dy, greaterThan(844 * 2 / 3));

    // Received on another phone: the page follows, and Receive goes away.
    live.add(
      request.copyWithReceipts(const {
        'line-1': TransferLineReceipt(received: 5),
      }),
    );
    await tester.pumpAndSettle();
    expect(receive, findsNothing);
  });

  testWidgets('long press selects only what this branch can approve', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(
      app(
        buckets: sortOrdersInbox(
          incomingOpen: [_pending()],
          incomingInTransit: const [],
          outgoingOpen: [arriving()],
        ),
        requests: [_pending(), arriving()],
        active: kimironko,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(OrdersInboxView)),
    );
    final approveRow = find.text(l10n.ordersToBranch('Remera'));
    final receiveRow = find.text(l10n.receiveFrom('Remera'));
    await tester.longPress(approveRow);
    await tester.pump();
    expect(container.read(selectionProvider), {'req-pending-0001'});

    // While selecting, a row this branch cannot approve neither joins the
    // selection nor opens.
    await tester.tap(receiveRow);
    await tester.pumpAndSettle();
    expect(container.read(selectionProvider), {'req-pending-0001'});
    expect(find.byType(OrdersInboxDetailScreen), findsNothing);

    // A tap on a selected row lets it go.
    await tester.tap(approveRow);
    await tester.pump();
    expect(container.read(selectionProvider), isEmpty);
    container.read(selectionProvider.notifier).deselectAll();
    await tester.pumpAndSettle();
  });
}
