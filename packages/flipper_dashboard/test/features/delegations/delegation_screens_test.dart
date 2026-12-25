import 'package:flipper_dashboard/features/delegations/delegation_helpers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart';
import 'package:flipper_dashboard/features/delegations/delegation_notification_listener.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperButton;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/providers/device_provider.dart';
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

TransactionDelegation _job(String status, String customer, int minute) =>
    TransactionDelegation(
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
    );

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
      List<TransactionDelegation> jobs,
    ) async {
      desktop(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            delegationsProvider.overrideWith((ref) => Stream.value(jobs)),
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
    // The listener shows the banner on the next frame but does not ask for
    // one, and an idle test has none coming.
    await tester.pump();
    tester.binding.scheduleFrame();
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
