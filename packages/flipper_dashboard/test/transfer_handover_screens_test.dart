import 'dart:async';

import 'package:flipper_dashboard/features/incoming_orders/widgets/action_row.dart';
import 'package:flipper_dashboard/features/transfer_handover/dispatch_sheet.dart';
import 'package:flipper_dashboard/features/transfer_handover/driver_deliveries_screen.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_nfc.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_screen.dart';
import 'package:flipper_dashboard/features/transfer_handover/receive_flow_screen.dart';
import 'package:flipper_dashboard/features/transfer_handover/transfer_received_screen.dart';
import 'package:flipper_dashboard/stock_transfer_receive_logic.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:mocktail/mocktail.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _Capella extends Mock implements DatabaseSyncInterface {}

/// The driver's phone as a card, without NFC.
class _FakeCard implements HandoverNfcCard {
  _FakeCard({this.isReady = false, this.refusals = 0});

  final bool isReady;

  /// How many shows fail before the card takes one.
  int refusals;
  final List<String> shown = [];
  DateTime? validUntil;
  int clears = 0;

  @override
  Future<bool> ready() async => isReady;

  @override
  Future<bool> show(String payload, DateTime validUntil) async {
    shown.add(payload);
    this.validUntil = validUntil;
    if (refusals > 0) {
      refusals--;
      return false;
    }
    return true;
  }

  @override
  Future<void> clear() async => clears++;
}

/// The receiver's reader; the test plays the phone being tapped.
class _FakeReader implements HandoverNfcReader {
  _FakeReader([this.tapMode = HandoverNfcMode.off]);

  final HandoverNfcMode tapMode;
  void Function(HandoverNfcEvent event)? emit;
  int starts = 0;
  int stops = 0;
  String? iosError;

  @override
  Future<HandoverNfcMode> mode() async => tapMode;

  @override
  Future<void> start({
    required void Function(HandoverNfcEvent event) onEvent,
    String? iosAlert,
  }) async {
    emit = onEvent;
    starts++;
  }

  @override
  Future<void> stop({String? iosError}) async {
    stops++;
    this.iosError = iosError ?? this.iosError;
  }
}

final _t0 = DateTime.utc(2026, 12, 2, 10, 0, 5);
final _secret = newHandoverSecret();

TransactionItem _line() => TransactionItem(
  id: 'line-1',
  name: 'Inyange Milk 1L',
  qty: 5,
  price: 900,
  discount: 0,
  prc: 900,
  ttCatCd: 'B',
  variantId: 'vSrc',
  quantityRequested: 5,
  quantityApproved: 5,
);

InventoryRequest _request({
  bool withDriver = false,
  DateTime? pickedUpAt,
  DateTime? handoverAt,
  DateTime? driverAssignedAt,
}) => InventoryRequest(
  id: 'req-1',
  mainBranchId: 'A',
  subBranchId: 'B',
  branchId: 'B',
  status: RequestStatus.approved,
  receiptRequired: true,
  transactionItems: [_line()],
  destVariants: const {'line-1': 'vDst'},
  driverUserId: withDriver ? 'driver-1' : null,
  driverName: withDriver ? 'Jean Ndayishimiye' : null,
  handoverSecret: withDriver ? _secret : null,
  pickedUpAt: pickedUpAt,
  handoverAt: handoverAt,
  driverAssignedAt: driverAssignedAt,
);

void main() {
  late _Capella capella;
  late MockSyncStrategy strategy;
  late InventoryRequest stored;
  late List<Map<String, dynamic>> writes;

  setUpAll(() => registerFallbackValue(<Variant>[]));

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    strategy = MockSyncStrategy();
    final box = MockBox();
    // The device id the receive claims carry is cached in local storage.
    when(
      () => box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    getIt.registerSingleton<LocalStorage>(box);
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
    when(() => capella.getVariant(id: 'vDst')).thenAnswer(
      (_) async => Variant(
        id: 'vDst',
        name: 'Inyange Milk 1L',
        branchId: 'B',
        productId: 'p1',
        retailPrice: 900,
        stockId: 'sDst',
      ),
    );
    when(() => capella.getStockById(id: 'sDst')).thenAnswer(
      (_) async => Stock(id: 'sDst', branchId: 'B', currentStock: 2),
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
    when(
      () => capella.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => null);
  });

  tearDown(() async => getIt.reset());

  Widget app(
    Widget home, {
    bool canOverride = false,
    Stream<List<InventoryRequest>>? deliveries,
    List<TransferDriver> drivers = const [],
    HandoverNfcCard? card,
    HandoverNfcReader? reader,
    Future<List<TransferDriver>> Function()? loadDrivers,
  }) {
    return ProviderScope(
      // A failing provider must stay failed, not retry on a timer.
      retry: (_, _) => null,
      overrides: [
        handoverNfcCardProvider.overrideWithValue(card ?? _FakeCard()),
        handoverNfcReaderProvider.overrideWithValue(reader ?? _FakeReader()),
        handoverUserIdProvider.overrideWithValue('user-1'),
        canOverrideHandoverProvider.overrideWithValue(canOverride),
        transferBranchNameProvider.overrideWith(
          (ref, id) => id == 'A' ? 'Kimironko' : 'Remera',
        ),
        transferDriversProvider.overrideWith(
          (ref) => loadDrivers?.call() ?? Future.value(drivers),
        ),
        if (deliveries != null)
          driverDeliveriesProvider.overrideWith((ref, _) => deliveries),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: home,
      ),
    );
  }

  final l10n = FlipperL10n.current;

  /// These are phone screens: lay them out at a phone's size.
  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
  }

  group('receive on a phone', () {
    testWidgets('no driver: count, one short, confirm, see what was lost', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(app(ReceiveFlowScreen(request: stored)));
      await tester.pumpAndSettle();

      expect(find.text(l10n.receiveCountTitle), findsOneWidget);
      expect(find.text(l10n.receiveArrivedOf(5, 5)), findsOneWidget);

      await tester.tap(
        find.bySemanticsLabel(l10n.receiveLess('Inyange Milk 1L')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.receiveArrivedOf(4, 5)), findsOneWidget);
      expect(find.text(l10n.transferReceiveLost(1)), findsOneWidget);

      await tester.tap(find.text(l10n.receiveConfirmItems(4)));
      await tester.pumpAndSettle();

      expect(find.text(l10n.receivedTitle), findsOneWidget);
      expect(find.text(l10n.receivedNoDriver), findsOneWidget);
      final claim =
          writes.first.entries.firstWhere((e) => e.key.startsWith('rc_')).value
              as Map;
      expect(claim['line'], 'line-1');
      expect(claim['received'], 4);
      expect(claim['lost'], 1);
    });

    testWidgets('All arrived puts every count back', (tester) async {
      phone(tester);
      await tester.pumpWidget(app(ReceiveFlowScreen(request: stored)));
      await tester.pumpAndSettle();
      await tester.tap(
        find.bySemanticsLabel(l10n.receiveLess('Inyange Milk 1L')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.receiveAllArrived));
      await tester.pumpAndSettle();
      expect(find.text(l10n.receiveArrivedOf(5, 5)), findsOneWidget);
    });

    testWidgets('a driver: wrong code shakes, the right one moves on', (
      tester,
    ) async {
      phone(tester);
      // The receive logic checks the code again against the real time.
      final now = DateTime.now().toUtc();
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      await tester.pumpWidget(
        app(
          ReceiveFlowScreen(
            request: stored,
            scans: scans.stream,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.receiveDriverTitle), findsOneWidget);
      expect(find.text(l10n.handoverScanTitle('Jean')), findsOneWidget);
      expect(find.text(l10n.handoverDriverCannot), findsNothing);

      final other = InventoryRequest(
        id: 'req-9',
        branchId: 'B',
        driverUserId: 'driver-1',
        handoverSecret: _secret,
      );
      scans.add(handoverPayload(other, now)!);
      await tester.pumpAndSettle();
      expect(find.text(l10n.handoverErrorWrongTransfer), findsOneWidget);

      scans.add(handoverPayload(stored, now)!);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(l10n.handoverDeliveredBy), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text(l10n.receiveCountTitle), findsOneWidget);

      await tester.tap(find.text(l10n.receiveConfirmItems(5)));
      await tester.pumpAndSettle();
      expect(writes.first['handoverMethod'], HandoverMethod.qr);
      expect(writes.first['handedOverBy'], 'driver-1');
      expect(find.text('Jean Ndayishimiye'), findsOneWidget);
    });

    testWidgets('a tap reads the driver\'s phone like a scan', (tester) async {
      phone(tester);
      final now = DateTime.now().toUtc();
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      final reader = _FakeReader(HandoverNfcMode.background);
      await tester.pumpWidget(
        app(
          ReceiveFlowScreen(
            request: stored,
            scans: scans.stream,
            clock: () => now,
          ),
          reader: reader,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Android listens without being asked.
      expect(reader.starts, 1);
      expect(find.text(l10n.handoverNfcReceiverHint('Jean')), findsOneWidget);
      expect(find.text(l10n.handoverNfcTapPhones), findsNothing);

      reader.emit!(const HandoverNfcTouched());
      await tester.pump();
      reader.emit!(const HandoverNfcFailed());
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l10n.handoverNfcReadFailed), findsOneWidget);

      // A driver whose Hand over is closed: not "hold on longer".
      reader.emit!(const HandoverNfcTouched());
      await tester.pump();
      reader.emit!(const HandoverNfcNotReady());
      await tester.pump();
      // Past the message's cross-fade.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(l10n.handoverNfcDriverNotReady), findsOneWidget);
      expect(find.text(l10n.handoverNfcReadFailed), findsNothing);

      // A wallet card resting on the phone says nothing new.
      reader.emit!(const HandoverNfcTouched());
      await tester.pump();
      reader.emit!(const HandoverNfcIgnored());
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l10n.handoverNfcDriverNotReady), findsOneWidget);
      expect(find.text(l10n.handoverNfcReadFailed), findsNothing);

      reader.emit!(HandoverNfcRead(handoverPayload(stored, now)!));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(l10n.handoverDeliveredBy), findsOneWidget);
      expect(reader.stops, greaterThanOrEqualTo(1));
      await tester.pumpAndSettle(const Duration(seconds: 1));

      await tester.tap(find.text(l10n.receiveConfirmItems(5)));
      await tester.pumpAndSettle();
      expect(writes.first['handoverMethod'], HandoverMethod.nfc);
      expect(writes.first['handedOverBy'], 'driver-1');
    });

    testWidgets('iPhone: Tap phones starts reading; a wrong tap ends it', (
      tester,
    ) async {
      phone(tester);
      final now = DateTime.now().toUtc();
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      final reader = _FakeReader(HandoverNfcMode.onDemand);
      await tester.pumpWidget(
        app(
          ReceiveFlowScreen(
            request: stored,
            scans: scans.stream,
            clock: () => now,
          ),
          reader: reader,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(reader.starts, 0);
      expect(find.text(l10n.handoverNfcReceiverHint('Jean')), findsNothing);

      await tester.tap(find.text(l10n.handoverNfcTapPhones));
      await tester.pump();
      expect(reader.starts, 1);

      final other = InventoryRequest(
        id: 'req-9',
        branchId: 'B',
        driverUserId: 'driver-1',
        handoverSecret: _secret,
      );
      reader.emit!(HandoverNfcRead(handoverPayload(other, now)!));
      await tester.pumpAndSettle();
      expect(find.text(l10n.handoverErrorWrongTransfer), findsOneWidget);
      expect(reader.iosError, l10n.handoverErrorWrongTransfer);
    });

    testWidgets('a manager can skip the handover, with a reason', (
      tester,
    ) async {
      phone(tester);
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      await tester.pumpWidget(
        app(
          ReceiveFlowScreen(request: stored, scans: scans.stream),
          canOverride: true,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.handoverDriverCannot));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.handoverReasonPhoneDead));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.handoverOverrideConfirm));
      await tester.pumpAndSettle();

      expect(find.text(l10n.receiveCountTitle), findsOneWidget);
      await tester.tap(find.text(l10n.receiveConfirmItems(5)));
      await tester.pumpAndSettle();
      expect(writes.first['handoverMethod'], HandoverMethod.override);
      expect(writes.first['handoverOverrideBy'], 'user-1');
      expect(
        writes.first['handoverOverrideReason'],
        l10n.handoverReasonPhoneDead,
      );
    });

    testWidgets('the typed code works too', (tester) async {
      phone(tester);
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      await tester.pumpWidget(
        app(ReceiveFlowScreen(request: stored, scans: scans.stream)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.handoverTypeCode));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('handover-code-input')),
        handoverCode(_secret, DateTime.now()),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text(l10n.receiveCountTitle), findsOneWidget);
    });
  });

  group('driver', () {
    testWidgets('My deliveries lists what to deliver, by stage', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(
        app(
          const DriverDeliveriesScreen(),
          deliveries: Stream.value([
            _request(withDriver: true),
            InventoryRequest(
              id: 'req-2',
              branchId: 'B',
              subBranchId: 'B',
              mainBranchId: 'A',
              receiptRequired: true,
              driverUserId: 'driver-1',
              pickedUpAt: _t0,
              transactionItems: [_line()],
            ),
          ]),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(l10n.myDeliveriesActiveCount(2)), findsOneWidget);
      expect(find.text('Remera'), findsNWidgets(2));
      expect(find.text(l10n.receiveFrom('Kimironko')), findsNWidgets(2));
      expect(find.text(l10n.deliveryStageReady.toUpperCase()), findsOneWidget);
      expect(
        find.text(l10n.deliveryStageOnTheWay.toUpperCase()),
        findsOneWidget,
      );
    });

    testWidgets('nothing to deliver: a calm empty state', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        app(const DriverDeliveriesScreen(), deliveries: Stream.value([])),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.myDeliveriesEmptyTitle), findsOneWidget);
    });

    testWidgets('Start delivery records the pickup', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        app(
          const DeliveryDetailScreen(requestId: 'req-1'),
          deliveries: Stream.value([_request(withDriver: true)]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.deliveryStart));
      await tester.pumpAndSettle();
      expect(writes.single.containsKey('pickedUpAt'), isTrue);
    });

    testWidgets('Hand over shows the code, then the confirmation', (
      tester,
    ) async {
      phone(tester);
      final feed = StreamController<List<InventoryRequest>>();
      addTearDown(feed.close);
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: feed.stream,
        ),
      );
      feed.add([_request(withDriver: true, pickedUpAt: _t0)]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final code = handoverCode(_secret, _t0);
      expect(
        find.text('${code.substring(0, 3)} ${code.substring(3)}'),
        findsOneWidget,
      );
      expect(find.text(l10n.handoverShowTo('Remera')), findsOneWidget);
      // The QR paints into its own layer, so its swap animation reuses it.
      final qr = find.byType(QrImageView);
      expect(qr, findsOneWidget);
      final boundary = tester.widget<RepaintBoundary>(
        find.ancestor(of: qr, matching: find.byType(RepaintBoundary)).first,
      );
      expect(
        boundary.key,
        ValueKey(handoverPayload(_request(withDriver: true), _t0)!),
      );

      feed.add([_request(withDriver: true, pickedUpAt: _t0, handoverAt: _t0)]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(l10n.handoverDoneTitle), findsOneWidget);
      expect(writes.single['driverConfirmedAt'], isNotNull);
      expect(writes.single['driverRequestDeliveryConfirmation'], isTrue);
    });

    testWidgets('Hand over also answers a tap while open', (tester) async {
      phone(tester);
      final feed = StreamController<List<InventoryRequest>>();
      addTearDown(feed.close);
      final card = _FakeCard(isReady: true);
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: feed.stream,
          card: card,
        ),
      );
      final request = _request(withDriver: true, pickedUpAt: _t0);
      feed.add([request]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text(l10n.handoverNfcHint), findsOneWidget);
      expect(card.shown, [handoverPayload(request, _t0)]);
      expect(
        card.validUntil,
        _t0.add(Duration(seconds: handoverSecondsLeft(_t0) + 2)),
      );

      // The same code is not handed over again every second.
      await tester.pump(const Duration(seconds: 1));
      expect(card.shown, hasLength(1));

      feed.add([_request(withDriver: true, pickedUpAt: _t0, handoverAt: _t0)]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(l10n.handoverDoneTitle), findsOneWidget);
      expect(card.clears, greaterThanOrEqualTo(1));
    });

    testWidgets('a code the card did not take is handed over again', (
      tester,
    ) async {
      phone(tester);
      final feed = StreamController<List<InventoryRequest>>();
      addTearDown(feed.close);
      final card = _FakeCard(isReady: true, refusals: 1);
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: feed.stream,
          card: card,
        ),
      );
      final request = _request(withDriver: true, pickedUpAt: _t0);
      feed.add([request]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(card.shown, [handoverPayload(request, _t0)]);

      // The next tick tries the same code again; once taken, it stops.
      await tester.pump(const Duration(seconds: 1));
      expect(card.shown, hasLength(2));
      await tester.pump(const Duration(seconds: 1));
      expect(card.shown, hasLength(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no NFC: Hand over shows only the QR', (tester) async {
      phone(tester);
      final feed = StreamController<List<InventoryRequest>>();
      addTearDown(feed.close);
      final card = _FakeCard();
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: feed.stream,
          card: card,
        ),
      );
      feed.add([_request(withDriver: true, pickedUpAt: _t0)]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(l10n.handoverNfcHint), findsNothing);
      expect(card.shown, isEmpty);

      await tester.pumpWidget(const SizedBox());
      expect(card.clears, 1);
    });
  });

  group('receive on a computer', () {
    void desktop(WidgetTester tester) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
    }

    Future<void> openReceive(
      WidgetTester tester, {
      required bool canOverride,
    }) async {
      desktop(tester);
      stored = _request(withDriver: true);
      await tester.pumpWidget(
        app(
          ProviderScope(
            overrides: [
              sideMenuShowIncomingOrdersProvider.overrideWithValue(true),
            ],
            child: Scaffold(
              body: TransferFollowUpRow(request: stored, isIncoming: false),
            ),
          ),
          canOverride: canOverride,
        ),
      );
      await tester.tap(find.text(l10n.transferReceive));
      await tester.pumpAndSettle();
      expect(find.text(l10n.handoverTypeCodeTitle), findsOneWidget);
    }

    testWidgets('a manager skips the code with a reason and finishes', (
      tester,
    ) async {
      await openReceive(tester, canOverride: true);

      // Changing their mind goes back to the code, not out of the flow.
      await tester.tap(find.text(l10n.handoverDriverCannot));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();
      expect(find.text(l10n.handoverTypeCodeTitle), findsOneWidget);

      await tester.tap(find.text(l10n.handoverDriverCannot));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.handoverReasonNoApp));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.handoverOverrideConfirm));
      await tester.pumpAndSettle();

      expect(find.text(l10n.transferReceiveTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm-receipt')));
      await tester.pumpAndSettle();
      expect(writes.first['handoverMethod'], HandoverMethod.override);
      expect(writes.first['handoverOverrideBy'], 'user-1');
      expect(writes.first['handoverOverrideReason'], l10n.handoverReasonNoApp);
    });

    testWidgets('a double tap on skip opens the reason once', (tester) async {
      await openReceive(tester, canOverride: true);
      final skip = tester
          .widget<TextButton>(find.byKey(const ValueKey('handover-skip')))
          .onPressed!;
      skip();
      skip();
      await tester.pumpAndSettle();
      expect(find.text(l10n.handoverOverrideTitle), findsOneWidget);
    });

    testWidgets('staff who are not managers are told to ask one', (
      tester,
    ) async {
      await openReceive(tester, canOverride: false);
      expect(find.text(l10n.handoverDriverCannot), findsNothing);
      expect(find.text(l10n.handoverAskManager), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(find.text(l10n.transferReceiveTitle), findsNothing);
      expect(writes, isEmpty);
    });

    testWidgets('the sender sees who it is waiting for, and no Receive', (
      tester,
    ) async {
      desktop(tester);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: TransferFollowUpRow(request: _request(), isIncoming: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.transferWaitingForBranch('Remera')),
        findsOneWidget,
      );
      expect(find.text(l10n.transferReceive), findsNothing);
    });
  });

  group('send', () {
    testWidgets('the sender picks a driver', (tester) async {
      phone(tester);
      DispatchChoice? choice;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  choice = await showDispatchSheet(
                    context,
                    destinationName: 'Remera',
                    summary: '1 item · 5 units',
                  );
                },
                child: const Text('go'),
              ),
            ),
          ),
          drivers: const [
            TransferDriver(
              userId: 'driver-1',
              name: 'Jean Ndayishimiye',
              phone: '0788000000',
            ),
          ],
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text(l10n.dispatchTitle('Remera')), findsOneWidget);
      expect(find.text(l10n.dispatchSend), findsOneWidget);
      await tester.tap(find.text('Jean Ndayishimiye'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.dispatchDriverNeedsPhone('Jean')), findsOneWidget);
      await tester.tap(find.text(l10n.dispatchSendWith('Jean')));
      await tester.pumpAndSettle();

      expect(choice?.driver?.userId, 'driver-1');
    });
  });

  group('driver helpers', () {
    test('initials and who counts as a driver', () {
      expect(
        const TransferDriver(userId: 'u', name: 'Jean Ndayishimiye').initials,
        'JN',
      );
      expect(const TransferDriver(userId: 'u', name: 'Aline').initials, 'A');
      expect(const TransferDriver(userId: 'u', name: '  ').initials, '?');

      final now = DateTime.utc(2026, 12, 2);
      final tenant = Tenant(userId: 'u', name: 'A', type: 'Agent');
      expect(isTransferDriver(tenant, const [], now), isFalse);
      expect(
        isTransferDriver(
          Tenant(userId: 'u', name: 'A', type: 'Driver'),
          const [],
          now,
        ),
        isTrue,
      );
      expect(
        isTransferDriver(tenant, [
          Access(userId: 'u', featureName: AppFeature.Driver, status: 'active'),
        ], now),
        isTrue,
      );
      expect(
        isTransferDriver(tenant, [
          Access(
            userId: 'u',
            featureName: AppFeature.Driver,
            status: 'inactive',
          ),
        ], now),
        isFalse,
      );

      final fields = driverAssignmentFields(
        const TransferDriver(userId: 'u', name: 'Jean'),
        at: now,
        secret: 'abc',
      );
      expect(fields, {
        'driverUserId': 'u',
        'driverName': 'Jean',
        'driverAssignedAt': now.toIso8601String(),
        'handoverSecret': 'abc',
      });
    });
  });

  group('reassigned and failed paths', () {
    final reassigned = _t0.add(const Duration(hours: 1));

    testWidgets('an earlier handover does not complete a new assignment', (
      tester,
    ) async {
      phone(tester);
      final feed = StreamController<List<InventoryRequest>>();
      addTearDown(feed.close);
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: feed.stream,
        ),
      );
      // Handed over at _t0 by the last driver, assigned again an hour later.
      feed.add([
        _request(
          withDriver: true,
          handoverAt: _t0,
          driverAssignedAt: reassigned,
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(l10n.handoverShowTo('Remera')), findsOneWidget);
      expect(find.text(l10n.handoverDoneTitle), findsNothing);
      expect(writes, isEmpty);

      feed.add([
        _request(
          withDriver: true,
          handoverAt: reassigned.add(const Duration(minutes: 20)),
          driverAssignedAt: reassigned,
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(l10n.handoverDoneTitle), findsOneWidget);
      expect(writes.single['driverConfirmedAt'], isNotNull);
    });

    testWidgets('a failed acknowledgement is offered again', (tester) async {
      phone(tester);
      var calls = 0;
      when(
        () => capella.updateStockRequestFields(
          requestId: any(named: 'requestId'),
          fields: any(named: 'fields'),
        ),
      ).thenAnswer((inv) async {
        if (calls++ == 0) throw StateError('offline');
        writes.add(
          Map<String, dynamic>.from(inv.namedArguments[#fields] as Map),
        );
      });
      await tester.pumpWidget(
        app(
          HandoverScreen(requestId: 'req-1', clock: () => _t0),
          deliveries: Stream.value([
            _request(withDriver: true, pickedUpAt: _t0, handoverAt: _t0),
          ]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(l10n.handoverDoneTitle), findsOneWidget);
      expect(find.text(l10n.handoverAckFailed), findsOneWidget);
      expect(writes, isEmpty);

      await tester.tap(find.text(l10n.retry));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes.single['driverRequestDeliveryConfirmation'], isTrue);
      expect(find.text(l10n.handoverAckFailed), findsNothing);
    });

    testWidgets('a reassigned delivery is the new driver\'s to start', (
      tester,
    ) async {
      phone(tester);
      final request = _request(
        withDriver: true,
        pickedUpAt: _t0,
        handoverAt: _t0,
        driverAssignedAt: reassigned,
      );
      await tester.pumpWidget(
        app(
          const DriverDeliveriesScreen(),
          deliveries: Stream.value([request]),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.myDeliveriesActiveCount(1)), findsOneWidget);
      expect(find.text(l10n.deliveryStageReady.toUpperCase()), findsOneWidget);

      await tester.pumpWidget(
        app(
          const DeliveryDetailScreen(requestId: 'req-1'),
          deliveries: Stream.value([request]),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.deliveryStart), findsOneWidget);
      expect(find.textContaining(l10n.deliveryPickedUpAt('')), findsNothing);
    });

    testWidgets('a pickup under this assignment shows its time', (
      tester,
    ) async {
      phone(tester);
      final at = reassigned.add(const Duration(minutes: 5));
      await tester.pumpWidget(
        app(
          const DeliveryDetailScreen(requestId: 'req-1'),
          deliveries: Stream.value([
            _request(
              withDriver: true,
              pickedUpAt: at,
              driverAssignedAt: reassigned,
            ),
          ]),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          l10n.deliveryPickedUpAt(DateFormat.Hm().format(at.toLocal())),
        ),
        findsOneWidget,
      );
    });

    Future<void> scanThenSwapDriver(
      WidgetTester tester, {
      required DateTime now,
      bool reloadFails = false,
    }) async {
      // Broadcast: the driver step listens again when it comes back.
      final scans = StreamController<String>.broadcast();
      addTearDown(scans.close);
      await tester.pumpWidget(
        app(
          ReceiveFlowScreen(
            request: stored,
            scans: scans.stream,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();
      scans.add(handoverPayload(stored, now)!);
      await tester.pump();
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text(l10n.receiveCountTitle), findsOneWidget);

      // Meanwhile the sender gave the transfer to another driver.
      stored = InventoryRequest(
        id: 'req-1',
        mainBranchId: 'A',
        subBranchId: 'B',
        branchId: 'B',
        status: RequestStatus.approved,
        receiptRequired: true,
        transactionItems: [_line()],
        destVariants: const {'line-1': 'vDst'},
        driverUserId: 'driver-2',
        driverName: 'Eric Mugisha',
        driverAssignedAt: now,
        handoverSecret: newHandoverSecret(),
      );
      if (reloadFails) {
        var reads = 0;
        when(
          () => capella.requests(requestId: any(named: 'requestId')),
        ).thenAnswer((_) async {
          // The receive reads it first; the reload after the refusal fails.
          if (reads++ > 0) throw StateError('offline');
          return [stored];
        });
      }
      await tester.tap(find.text(l10n.receiveConfirmItems(5)));
      await tester.pumpAndSettle();
      expect(writes, isEmpty, reason: 'nothing received without a proof');
      expect(find.text(l10n.handoverErrorExpired), findsOneWidget);
    }

    testWidgets('a refused proof reloads the transfer for the new driver', (
      tester,
    ) async {
      phone(tester);
      stored = _request(withDriver: true);
      await scanThenSwapDriver(tester, now: DateTime.now().toUtc());
      expect(find.text(l10n.handoverScanTitle('Eric')), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a refused proof with no reload scans the same driver again', (
      tester,
    ) async {
      phone(tester);
      stored = _request(withDriver: true);
      await scanThenSwapDriver(
        tester,
        now: DateTime.now().toUtc(),
        reloadFails: true,
      );
      expect(find.text(l10n.handoverScanTitle('Jean')), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('stock not credited yet: no green check, says it is pending', (
      tester,
    ) async {
      phone(tester);
      await tester.pumpWidget(
        app(
          TransferReceivedScreen(
            request: _request(),
            result: const TransferReceiveResult(
              receivedUnits: 5,
              failedLines: 1,
            ),
            receivedAt: _t0,
          ),
        ),
      );
      // The card fades in after a short delay.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text(l10n.receivedPendingTitle), findsOneWidget);
      expect(find.text(l10n.receivedPendingHint), findsOneWidget);
      expect(find.text(l10n.receivedTitle), findsNothing);
    });

    testWidgets('staff that failed to load can be loaded again', (
      tester,
    ) async {
      phone(tester);
      var loads = 0;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDispatchSheet(
                  context,
                  destinationName: 'Remera',
                  summary: '1 item · 5 units',
                ),
                child: const Text('go'),
              ),
            ),
          ),
          loadDrivers: () async {
            if (loads++ == 0) throw StateError('offline');
            return const [TransferDriver(userId: 'driver-1', name: 'Jean')];
          },
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.dispatchDriversFailed), findsOneWidget);
      expect(find.text(l10n.dispatchNoDriversYet), findsNothing);

      await tester.tap(find.text(l10n.retry));
      await tester.pumpAndSettle();
      expect(find.text('Jean'), findsOneWidget);
      expect(find.text(l10n.dispatchDriversFailed), findsNothing);
    });

    testWidgets('the six code boxes fit a 320-wide phone', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      stored = _request(withDriver: true);
      final scans = StreamController<String>();
      addTearDown(scans.close);
      await tester.pumpWidget(
        app(ReceiveFlowScreen(request: stored, scans: scans.stream)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.handoverTypeCode));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(l10n.handoverTypeCodeTitle), findsOneWidget);
    });
  });
}
