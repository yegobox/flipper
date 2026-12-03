import 'dart:async';

import 'package:flipper_dashboard/checkout.dart' show OrderStatus;
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_request_table.dart'
    show requestReference;
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_detail.dart';
import 'package:flipper_dashboard/features/incoming_orders/mobile/orders_inbox_view.dart';
import 'package:flipper_dashboard/features/incoming_orders/screens/incoming_orders_screen.dart'
    show OmDirection;
import 'package:flipper_dashboard/features/incoming_orders/widgets/action_row.dart'
    show voidSmsRequesterBranchId;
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
InventoryRequest _pending() => InventoryRequest(
  id: 'req-pending-0001',
  mainBranchId: 'A',
  subBranchId: 'B',
  branchId: 'B',
  status: RequestStatus.pending,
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
    required OmDirection direction,
    required List<InventoryRequest> requests,
    required Branch active,
    Stream<InventoryRequest?>? live,
    ValueChanged<OmDirection>? onDirection,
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
            direction: direction,
            onDirection: onDirection ?? (_) {},
            shopAvailable: false,
            newOnline: 0,
            incomingCount: null,
            outgoingCount: null,
            orderStatus: OrderStatus.pending,
            onStatusChanged: (_) {},
            requestsAsync: AsyncValue.data(requests),
            branchAsync: AsyncValue.data(active),
            status: RequestStatus.pending,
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

  testWidgets('incoming: what needs this branch first, then the rest by day', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(
      app(
        direction: OmDirection.incoming,
        requests: [_inTransit(), _pending()],
        active: kimironko,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(l10n.ordersInboxNeedsYou.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.smsReviewYesterday.toUpperCase()), findsOneWidget);
    // Both rows name the branch that asked.
    expect(find.text('Remera'), findsNWidgets(2));
    // Only the pending one has a next step here.
    expect(find.text(l10n.incomingOrdersApprove), findsOneWidget);
    // "Needs you" sits above the day group.
    expect(
      tester.getTopLeft(find.text(l10n.ordersInboxNeedsYou.toUpperCase())).dy,
      lessThan(
        tester.getTopLeft(find.text(l10n.smsReviewYesterday.toUpperCase())).dy,
      ),
    );
  });

  testWidgets('outgoing: an arriving transfer asks to be received', (
    tester,
  ) async {
    phone(tester);
    await tester.pumpWidget(
      app(
        direction: OmDirection.outgoing,
        requests: [_inTransit(createdAt: _now)],
        active: remera,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Kimironko'), findsOneWidget);
    expect(find.text(l10n.transferReceive), findsOneWidget);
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
        direction: OmDirection.outgoing,
        requests: [request],
        active: remera,
        live: live.stream,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Kimironko'));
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
        direction: OmDirection.incoming,
        requests: [_pending(), _inTransit()],
        active: kimironko,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(OrdersInboxView)),
    );
    await tester.longPress(find.text('Remera').first);
    await tester.pump();
    expect(container.read(selectionProvider), {'req-pending-0001'});

    // While selecting, a row this branch cannot approve neither joins the
    // selection nor opens.
    await tester.tap(find.text('Remera').last);
    await tester.pumpAndSettle();
    expect(container.read(selectionProvider), {'req-pending-0001'});
    expect(find.byType(OrdersInboxDetailScreen), findsNothing);

    // A tap on a selected row lets it go.
    await tester.tap(find.text('Remera').first);
    await tester.pump();
    expect(container.read(selectionProvider), isEmpty);
    container.read(selectionProvider.notifier).deselectAll();
    await tester.pumpAndSettle();
  });
}
