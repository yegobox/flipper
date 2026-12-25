import 'dart:async';

import 'package:flipper_dashboard/features/delegations/delegation_helpers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart';
import 'package:flipper_dashboard/features/delegations/delegation_notification_listener.dart';
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperButton;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/models/transaction_delegation.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

TransactionDelegation _job(
  String status,
  String customer,
  int minute, {
  String? step,
}) => TransactionDelegation(
  id: status,
  transactionId: 'txn-$status',
  branchId: 'b1',
  status: status,
  receiptType: 'NS',
  paymentType: 'CASH',
  subTotal: 1500,
  customerName: customer,
  delegatedFromDevice: 'till-2',
  delegatedAt: DateTime(2026, 12, 24, 10, minute),
  step: step,
);

class _Store extends Mock implements DittoDelegationJobStore {}

/// The print delegation screens use the app's own tokens. They had a green
/// theme of their own, so these pin the colours that must not come back.
void main() {
  late MockBox box;
  late MockDatabaseSync db;
  final l10n = FlipperL10n.current;

  setUp(() async {
    await getIt.reset();
    box = MockBox();
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getThisDeviceId()).thenReturn('this-till');
    when(() => box.selectedDelegationDeviceId()).thenReturn('counter');
    when(() => box.enableDebug()).thenReturn(false);
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(true);
    when(() => box.readString(key: any(named: 'key'))).thenReturn('counter');
    when(
      () => box.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    db = MockDatabaseSync();
    final strategy = MockSyncStrategy();
    when(() => strategy.legacy).thenReturn(db);
    when(() => strategy.current).thenReturn(db);
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
  });
  tearDown(() async => getIt.reset());

  Widget app(Widget home) => MaterialApp(
    navigatorKey: StackedService.navigatorKey,
    locale: const Locale('en'),
    localizationsDelegates: FlipperLocalizationDelegates.delegates,
    supportedLocales: FlipperLocalizationDelegates.supportedLocales,
    home: home,
  );

  void desktop(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 1000);
    addTearDown(tester.view.reset);
  }

  group('list', () {
    Future<void> pump(
      WidgetTester tester,
      List<TransactionDelegation> jobs, {
      DittoDelegationJobStore? store,
    }) async {
      desktop(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            delegationsProvider.overrideWith((ref) => Stream.value(jobs)),
            if (store != null) delegationStoreProvider.overrideWithValue(store),
          ],
          child: app(const DelegationListScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('jobs show their status; search and filters narrow them', (
      tester,
    ) async {
      await pump(tester, [
        _job('completed', 'Aline', 1),
        _job('failed', 'Eric', 2),
        _job('delegated', 'Grace', 3),
      ]);
      expect(find.text('Aline'), findsOneWidget);
      expect(find.text('Eric'), findsOneWidget);
      expect(find.text('Grace'), findsOneWidget);
      // Only the failed one can be retried, in the brand blue.
      final retry = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.refresh_rounded),
      );
      expect(retry.color, PosTokens.blue);

      await tester.enterText(find.byType(TextField), 'eric');
      await tester.pumpAndSettle();
      expect(find.text('Aline'), findsNothing);
      expect(find.text('Eric'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Aline'), findsOneWidget);

      await tester.tap(find.text(l10n.delegationStatusCompleted).first);
      await tester.pumpAndSettle();
      expect(find.text('Aline'), findsOneWidget);
      expect(find.text('Grace'), findsNothing);
      final chip = tester.widget<Material>(
        find
            .ancestor(
              of: find.text(l10n.delegationStatusCompleted).first,
              matching: find.byType(Material),
            )
            .first,
      );
      expect(chip.color, PosTokens.blue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('signed but not printed can be printed again', (tester) async {
      final store = _Store();
      await pump(tester, [
        _job('completed', 'Aline', 1, step: 'printFailed'),
      ], store: store);
      expect(
        ProviderContainer().read(delegationStoreProvider),
        isA<DittoDelegationJobStore>(),
      );
      Future<void> retry(Future<bool> Function() result, String said) async {
        when(() => store.retry('completed')).thenAnswer((_) => result());
        await tester.tap(find.byIcon(Icons.refresh_rounded));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(said), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 5));
      }

      await retry(() async => true, l10n.delegationRetryQueued);
      // It moved on meanwhile, or could not be saved: never "queued".
      await retry(() async => false, l10n.delegationRetryError);
      await retry(
        () async => throw StateError('no store'),
        l10n.delegationRetryError,
      );
    });

    testWidgets('nobody knows if RRA signed it: the person is asked', (
      tester,
    ) async {
      final answers = <(String, bool)>[];
      Object? failure;
      final store = _Store();
      final asked = DelegationJob({'_id': 'failed', 'delegatedAt': 'first'});
      when(() => store.read('failed')).thenAnswer((_) async => asked);
      for (final hasIt in [true, false]) {
        when(() => store.answerUnknown(asked, hasIt: hasIt)).thenAnswer((
          _,
        ) async {
          if (failure != null) throw failure;
          answers.add(('failed', hasIt));
          return true;
        });
      }
      await pump(tester, [
        _job('failed', 'Eric', 2, step: 'signUnknown'),
      ], store: store);
      Future<void> choose(String button) async {
        await tester.tap(find.byIcon(Icons.refresh_rounded));
        await tester.pumpAndSettle();
        expect(find.text(l10n.delegationCheckRraTitle), findsOneWidget);
        await tester.tap(find.text(button));
        await tester.pumpAndSettle(const Duration(seconds: 5));
      }

      await choose(l10n.cancel);
      expect(answers, isEmpty);
      await choose(l10n.delegationCheckRraHasIt);
      await choose(l10n.delegationCheckRraSignNow);
      failure = StateError('no store');
      await choose(l10n.delegationCheckRraHasIt);
      expect(answers, [('failed', true), ('failed', false)]);

      // The job is gone, or cannot be read: nobody is asked.
      for (final read in <Future<DelegationJob?> Function()>[
        () async => null,
        () async => throw StateError('no store'),
      ]) {
        when(() => store.read('failed')).thenAnswer((_) => read());
        await tester.tap(find.byIcon(Icons.refresh_rounded));
        await tester.pumpAndSettle(const Duration(seconds: 5));
        expect(find.text(l10n.delegationCheckRraTitle), findsNothing);
      }
    });

    testWidgets('nothing yet shows this device id; About explains', (
      tester,
    ) async {
      await pump(tester, []);
      expect(find.text(l10n.delegationEmptyTitle), findsOneWidget);
      expect(find.text('this-till'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.info_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.text(l10n.delegationAboutTitle), findsOneWidget);
      await tester.tap(find.text(l10n.delegationGotIt));
      await tester.pumpAndSettle();
      expect(find.text(l10n.delegationAboutTitle), findsNothing);
    });

    testWidgets('no branch, and a failed load, both say so', (tester) async {
      desktop(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            delegationsProvider.overrideWith((ref) => Stream.error('boom')),
          ],
          child: app(const DelegationListScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('boom'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      when(() => box.getBranchId()).thenReturn(null);
      await pump(tester, []);
      expect(find.text(l10n.noBranchSelected), findsOneWidget);
    });

    test('done is green, waiting amber, failed red', () {
      expect(DelegationHelpers.statusColor('completed'), PosTokens.gainInk);
      expect(DelegationHelpers.statusColor('delegated'), PosTokens.warnInk);
      expect(DelegationHelpers.statusColor('failed'), PosTokens.lossInk);
      expect(DelegationHelpers.statusColor('processing'), PosTokens.ink2);
      expect(DelegationHelpers.statusTint('completed'), PosTokens.gainTint);
      expect(DelegationHelpers.statusTint('failed'), PosTokens.lossTint);
      expect(DelegationHelpers.statusTint('processing'), PosTokens.surface2);
    });
  });

  testWidgets('settings: name this till and pick the computer that prints', (
    tester,
  ) async {
    desktop(tester);
    final devices = [
      Device(id: 'this-till', deviceName: 'macos', friendlyName: 'Till 2'),
      Device(
        id: 'counter',
        deviceName: 'windows',
        friendlyName: 'Front counter',
        phone: '0780000000',
      ),
      Device(id: 'office', deviceName: 'windows'),
    ];
    when(
      () => db.getDevicesByBranch(branchId: 'b1'),
    ).thenAnswer((_) async => devices);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          devicesForBranchProvider(
            branchId: 'b1',
          ).overrideWith((ref) async => devices),
        ],
        child: app(
          const Scaffold(
            body: SingleChildScrollView(child: TransactionDelegationSettings()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(l10n.printDelegationTitle), findsOneWidget);
    expect(find.text('Till 2'), findsOneWidget);
    expect(find.text('Front counter'), findsOneWidget);
    expect(
      tester.widget<Switch>(find.byType(Switch)).activeTrackColor,
      PosTokens.blue,
    );

    expect(
      tester.widget<FlipperButton>(find.byType(FlipperButton)).color,
      PosTokens.blue,
    );

    await tester.tap(find.text('windows').last);
    await tester.pumpAndSettle();
    verify(
      () => box.writeString(key: 'selectedDelegationDeviceId', value: 'office'),
    ).called(1);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('settings: says when no other computer is there', (tester) async {
    desktop(tester);
    when(
      () => db.getDevicesByBranch(branchId: 'b1'),
    ).thenAnswer((_) async => const []);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          devicesForBranchProvider(
            branchId: 'b1',
          ).overrideWith((ref) async => const []),
        ],
        child: app(
          const Scaffold(
            body: SingleChildScrollView(child: TransactionDelegationSettings()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.printDelegationNoDevicesLoaded), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  Widget settings(
    Future<List<Device>> Function() devices, {
    String? dittoName,
  }) => ProviderScope(
    retry: (_, _) => null,
    overrides: [
      devicesForBranchProvider(branchId: 'b1').overrideWith((ref) => devices()),
    ],
    child: app(
      Scaffold(
        body: SingleChildScrollView(
          child: TransactionDelegationSettings(debugDittoName: dittoName),
        ),
      ),
    ),
  );

  void noDevices() => when(
    () => db.getDevicesByBranch(branchId: 'b1'),
  ).thenAnswer((_) async => const []);

  Color? colorOf(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style?.color;

  testWidgets('settings: a card holds the place while the switch saves', (
    tester,
  ) async {
    desktop(tester);
    noDevices();
    final saved = Completer<void>();
    when(
      () => box.writeBool(key: 'enableTransactionDelegation', value: false),
    ).thenAnswer((_) => saved.future);
    await tester.pumpWidget(settings(() async => const []));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(find.byType(Switch), findsNothing);
    final card = tester.widget<Container>(
      find
          .ancestor(
            of: find.byType(CircularProgressIndicator),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(
      (card.decoration! as BoxDecoration).border,
      Border.all(color: PosTokens.line),
    );

    saved.complete();
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('settings: a till with no id yet says so in amber', (
    tester,
  ) async {
    desktop(tester);
    when(() => box.getThisDeviceId()).thenReturn(null);
    await tester.pumpWidget(settings(() async => const []));
    // It waits up to 5 seconds, half a second at a time, for the id.
    for (var i = 0; i < 11; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();
    expect(
      colorOf(tester, l10n.printDelegationDeviceIdMissing),
      PosTokens.warnInk,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('settings: shows the Ditto name, and a failed list in red', (
    tester,
  ) async {
    desktop(tester);
    noDevices();
    await tester.pumpWidget(
      settings(() async => throw 'offline', dittoName: 'till-2-ditto'),
    );
    await tester.pumpAndSettle();
    expect(
      colorOf(tester, l10n.printDelegationDeviceName('till-2-ditto')),
      PosTokens.ink3,
    );
    expect(
      colorOf(tester, l10n.printDelegationLoadDevicesError('offline')),
      PosTokens.lossInk,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('settings: a phone is told what to pick', (tester) async {
    desktop(tester);
    noDevices();
    await tester.pumpWidget(settings(() async => const []));
    await tester.pumpAndSettle();
    expect(
      colorOf(tester, l10n.printDelegationMobileTargetHint),
      PosTokens.ink2,
    );
    expect(find.text(l10n.printDelegationThisDevice), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a waiting request is amber, a finished one green', (
    tester,
  ) async {
    Future<Color?> ink(String status) async {
      await tester.pumpWidget(
        app(Scaffold(body: OrdersStatusChip(status: status))),
      );
      return tester
          .widget<Text>(
            find.descendant(
              of: find.byType(OrdersStatusChip),
              matching: find.byType(Text),
            ),
          )
          .style
          ?.color;
    }

    expect(await ink(RequestStatus.pending), PosTokens.warnInk);
    expect(await ink(RequestStatus.fulfilled), PosTokens.gainInk);
  });

  testWidgets('with no navigator yet the banner falls back to a toast', (
    tester,
  ) async {
    await tester.pumpWidget(
      OverlaySupport.global(
        child: const DelegationNotificationListener(
          child: MaterialApp(home: Scaffold()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    EventBus().fire(
      const DelegationReceivedEvent(
        transactionId: 'toast-1',
        title: 'New receipt to print',
        body: 'RWF 900 from Till 3',
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(colorOf(tester, 'New receipt to print'), Colors.white);
    expect(colorOf(tester, 'RWF 900 from Till 3'), Colors.white);
    // The toast leaves by itself; its timer only starts once it is shown.
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('New receipt to print'), findsNothing);
  });

  testWidgets('an arriving job shows a blue banner that can be closed', (
    tester,
  ) async {
    desktop(tester);
    await tester.pumpWidget(
      DelegationNotificationListener(child: app(const Scaffold())),
    );
    await tester.pumpAndSettle();
    EventBus().fire(
      const DelegationReceivedEvent(
        transactionId: 'banner-1',
        title: 'New receipt to print',
        body: 'RWF 1,500 from Till 2',
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('New receipt to print'), findsOneWidget);
    expect(find.text(l10n.delegationBannerTapToOpen), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == PosTokens.blue,
      ),
      findsOneWidget,
    );
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('New receipt to print'), findsNothing);
  });
}
