import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_dashboard/features/delegations/open_sent_receipt.dart';
import 'package:flipper_dashboard/features/delegations/delegation_helpers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart';
import 'package:flipper_dashboard/features/delegations/delegation_measure.dart';
import 'package:flipper_dashboard/features/delegations/delegation_notification_listener.dart';
import 'package:flipper_dashboard/features/delegations/delegation_offline_note.dart';
import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/transaction_delegation_settings.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageCard;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/notifications/interfaces/notification_interface.dart';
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
  Map<String, dynamic>? data,
}) => TransactionDelegation(
  additionalData: data,
  selectedDelegationDeviceId: 'counter',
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

class _Stations extends Fake implements PrinterStationStore {
  List<PrinterStation> said = const [];
  @override
  Stream<List<PrinterStation>> watch(String branchId) => Stream.value(said);
}

class _Jobs extends Fake implements DittoDelegationJobStore {
  final sent = <DelegationJob>[];
  Object? failure;
  final _changes = StreamController<DelegationJob?>.broadcast();

  @override
  Future<void> sendToPrint(DelegationJob job) async {
    if (failure != null) throw failure!;
    sent.add(job);
  }

  @override
  Stream<DelegationJob?> watchJob(String id) =>
      _changes.stream.where((job) => job?.id == id);

  void report(DelegationStep step, {String? error}) => _changes.add(
    DelegationJob({...sent.last.doc, 'step': step.name, 'errorMessage': error}),
  );
}

class _System extends Fake implements NotificationInterface {
  final shown = <(String, String)>[];
  Object? failure;

  @override
  Future<bool?> requestPermission() async => true;

  @override
  Future<void> showNotification({
    int? id,
    required String title,
    required String body,
    String? payload,
  }) async {
    if (failure != null) throw failure!;
    shown.add((title, body));
  }
}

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
    // The computer that prints: it opens on what others sent here.
    setUp(
      () => when(
        () => box.readBool(key: 'enableTransactionDelegation'),
      ).thenReturn(false),
    );

    Future<void> pump(
      WidgetTester tester,
      List<TransactionDelegation> jobs, {
      DittoDelegationJobStore? store,
      Future<Uint8List> Function(DelegationJob)? layOut,
    }) async {
      desktop(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            delegationsProvider.overrideWith((ref) => Stream.value(jobs)),
            if (store != null) delegationStoreProvider.overrideWithValue(store),
            if (layOut != null)
              sentReceiptPdfProvider.overrideWithValue(layOut),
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

    testWidgets('one an older version left failed is checked with RRA first', (
      tester,
    ) async {
      final store = _Store();
      when(() => store.read('failed')).thenAnswer((_) async => null);
      await pump(tester, [_job('failed', 'Eric', 2)], store: store);
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      verify(() => store.read('failed')).called(1);
      verifyNever(() => store.retry(any()));
    });

    testWidgets('no printer here: a finished receipt opens as a PDF', (
      tester,
    ) async {
      final store = _Store();
      final signed = DelegationJob({'_id': 'completed'});
      final answers = <DelegationJob?>[signed, null];
      when(
        () => store.read('completed'),
      ).thenAnswer((_) async => answers.removeAt(0));
      final laidOut = <DelegationJob>[];
      await pump(
        tester,
        [
          _job('completed', 'Eric', 3, step: 'printFailed'),
          // Nothing to show: not signed, or only a person says it is.
          _job('failed', 'Aline', 2, step: 'signFailed'),
          _job('delegated', 'Alice', 1, step: 'confirmed'),
        ],
        store: store,
        layOut: (job) async {
          laidOut.add(job);
          throw Exception('no font');
        },
      );
      final button = find.text(l10n.delegationOpenPdf);
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(laidOut, [signed]);
      expect(find.text('no font'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));

      // The job is gone.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(laidOut, hasLength(1));
      expect(tester.takeException(), isNull);
      verifyNever(() => store.retry(any()));
    });

    testWidgets('sent from here: says what, to which computer, and whether it '
        'is printed or a PDF', (tester) async {
      when(
        () => box.readBool(key: 'enableTransactionDelegation'),
      ).thenReturn(true);
      desktop(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            devicesForBranchProvider(branchId: 'b1').overrideWith(
              (ref) => [
                Device(
                  id: 'counter',
                  deviceName: 'windows',
                  friendlyName: 'Front counter',
                ),
              ],
            ),
            sentDelegationsProvider.overrideWith(
              (ref) => Stream.value([
                _job(
                  'completed',
                  'Eric',
                  3,
                  step: 'printFailed',
                  data: {
                    'itemSnapshots': [
                      {'name': 'Milk', 'qty': 2},
                      {'name': 'Bread', 'qty': 1.5},
                      {'name': 'Tea', 'qty': null},
                      {'name': 'Salt', 'qty': 1},
                      'unreadable',
                    ],
                  },
                ),
                _job('print_done', 'Aline', 2),
                _job('failed', 'Alice', 1, step: 'signFailed'),
              ]),
            ),
          ],
          child: app(const DelegationListScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 × Milk, 1.5 × Bread, 1 × Tea, +1'), findsOneWidget);
      expect(
        find.text(l10n.delegationSentTo('Front counter')),
        findsNWidgets(3),
      );
      final ready = find.text(l10n.delegationPdfReady.toUpperCase());
      expect(tester.widget<Text>(ready).style?.color, PosTokens.warnInk);
      expect(find.text(l10n.delegationPrinted.toUpperCase()), findsOneWidget);
      expect(
        find.text(l10n.delegationStatusFailed.toUpperCase()),
        findsOneWidget,
      );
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

    testWidgets('a print-only receipt is asked for again, never signed', (
      tester,
    ) async {
      final store = _Store();
      when(() => store.retry('print_failed')).thenAnswer((_) async => true);
      await pump(tester, [
        _job('print_failed', 'Aline', 1, step: 'printFailed'),
        _job('print_done', 'Eric', 2, step: 'printed'),
        _job('print_queued', 'Grace', 3, step: 'sent'),
      ], store: store);
      expect(find.text(l10n.delegationPdfReady.toUpperCase()), findsOneWidget);
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      verify(() => store.retry('print_failed')).called(1);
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

  group('settings', () {
    final now = DateTime.now().toUtc().toIso8601String();
    final devices = [
      Device(id: 'this-till', deviceName: 'macos', friendlyName: 'Till 2'),
      Device(
        id: 'counter',
        deviceName: 'windows',
        friendlyName: 'Front counter',
      ),
      Device(id: 'office', deviceName: 'windows'),
      Device(id: 'phone', deviceName: 'android', friendlyName: 'Aline phone'),
    ];
    late _Stations stations;
    late _Jobs jobs;
    late List<String> measured;
    late ValueNotifier<bool> isOpen;

    setUp(() {
      measured = [];
      isOpen = ValueNotifier(true);
      stations = _Stations();
      jobs = _Jobs();
    });

    Future<void> pump(
      WidgetTester tester, {
      Future<List<Device>> Function()? load,
      String? dittoName,
      bool settle = true,
    }) async {
      desktop(tester);
      when(
        () => db.getDevicesByBranch(branchId: 'b1'),
      ).thenAnswer((_) async => devices);
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            devicesForBranchProvider(
              branchId: 'b1',
            ).overrideWith((ref) => load != null ? load() : devices),
            printerStationStoreProvider.overrideWithValue(stations),
            delegationStoreProvider.overrideWithValue(jobs),
            delegationMeasureProvider.overrideWithValue(
              (event, about) => measured.add('$event ${about['outcome']}'),
            ),
          ],
          child: app(
            Scaffold(
              body: SingleChildScrollView(
                child: ValueListenableBuilder(
                  valueListenable: isOpen,
                  builder: (_, open, _) => open
                      ? TransactionDelegationSettings(debugDittoName: dittoName)
                      : const SizedBox(),
                ),
              ),
            ),
          ),
        ),
      );
      if (settle) await tester.pumpAndSettle();
    }

    Color? colorOf(WidgetTester tester, String text) =>
        tester.widget<Text>(find.text(text)).style?.color;

    void printsHere() => when(
      () => box.readBool(key: 'enableTransactionDelegation'),
    ).thenReturn(false);

    testWidgets('three choices; printing here needs no computer', (
      tester,
    ) async {
      printsHere();
      await pump(tester);
      expect(find.text(l10n.delegationModeHere), findsOneWidget);
      expect(find.text(l10n.delegationModeSign), findsOneWidget);
      expect(find.text(l10n.delegationChooseComputer), findsNothing);
      expect(find.text('Till 2'), findsOneWidget, reason: 'its own name');

      await tester.tap(find.text(l10n.delegationModePrint));
      await tester.pumpAndSettle();
      verify(
        () => box.writeString(key: 'delegationMode', value: 'printOnly'),
      ).called(1);
      verify(
        () => box.writeBool(key: 'enableTransactionDelegation', value: false),
      ).called(1);
      expect(find.text(l10n.delegationChooseComputer), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a choice that could not be saved is not shown as made', (
      tester,
    ) async {
      printsHere();
      when(
        () => box.writeString(
          key: 'delegationMode',
          value: any(named: 'value'),
        ),
      ).thenThrow(StateError('disk full'));
      await pump(tester);
      await tester.tap(find.text(l10n.delegationModeSign));
      await tester.pump();
      await tester.pump();
      expect(find.text(l10n.delegationChooseComputer), findsNothing);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });

    testWidgets('the other computers show how they are doing, and one is '
        'picked', (tester) async {
      stations.said = [
        PrinterStation(
          deviceId: 'counter',
          branchId: 'b1',
          printer: 'POS-80',
          at: now,
        ),
        PrinterStation(
          deviceId: 'office',
          branchId: 'b1',
          hasProblem: true,
          at: now,
        ),
      ];
      await pump(tester);
      expect(
        colorOf(tester, '${l10n.delegationReady} · POS-80'),
        PosTokens.gainInk,
      );
      expect(colorOf(tester, l10n.delegationPrinterProblem), PosTokens.warnInk);
      expect(find.text('Aline phone'), findsNothing);

      await tester.tap(find.text('windows'));
      await tester.pumpAndSettle();
      verify(
        () =>
            box.writeString(key: 'selectedDelegationDeviceId', value: 'office'),
      ).called(1);
      verify(
        () => box.writeString(
          key: 'selectedDelegationDeviceName',
          value: any(named: 'value'),
        ),
      ).called(1);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a computer that could not be saved is not shown as picked', (
      tester,
    ) async {
      when(
        () => box.writeString(
          key: 'selectedDelegationDeviceId',
          value: any(named: 'value'),
        ),
      ).thenThrow(StateError('disk full'));
      await pump(tester);
      await tester.tap(find.text('windows'));
      await tester.pump();
      await tester.pump();
      verifyNever(
        () => box.writeString(
          key: 'selectedDelegationDeviceName',
          value: any(named: 'value'),
        ),
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a computer that has not looked for its printer says so', (
      tester,
    ) async {
      stations.said = [
        PrinterStation(deviceId: 'counter', branchId: 'b1', at: now),
      ];
      await pump(tester);
      expect(find.text(l10n.delegationPrinterUnchecked), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('an old message is checked first; a computer that never said '
        'anything is not seen yet', (tester) async {
      stations.said = [
        PrinterStation(
          deviceId: 'counter',
          branchId: 'b1',
          printer: 'POS-80',
          at: '2020-01-01T00:00:00Z',
        ),
      ];
      await pump(tester);
      expect(find.text(l10n.delegationChecking), findsOneWidget);
      expect(find.text(l10n.delegationNotSeen), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a test print says it works, or why not', (tester) async {
      await pump(tester);
      Future<void> send() async {
        await tester.tap(find.text(l10n.delegationTestSend));
        await tester.pump();
        await tester.pump();
      }

      await send();
      final job = jobs.sent.single;
      expect(job.isTest, isTrue);
      expect(job.doc['selectedDelegationDeviceId'], 'counter');
      expect(job.data['page'], contains(l10n.delegationTestPageFrom('Till 2')));
      expect(
        find.text(l10n.delegationTillSending('Front counter')),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 11));
      expect(
        colorOf(tester, l10n.delegationNoAnswer('Front counter')),
        PosTokens.warnInk,
      );
      // It can be tried again.
      await send();
      expect(jobs.sent, hasLength(2));
      // It was only slow.
      jobs.report(DelegationStep.received);
      await tester.pump();
      expect(
        find.text(l10n.delegationTillPrinting('Front counter')),
        findsOneWidget,
      );
      jobs.report(DelegationStep.printed);
      await tester.pumpAndSettle();
      expect(
        colorOf(tester, l10n.delegationTestWorks('Front counter')),
        PosTokens.gainInk,
      );

      await send();
      jobs.report(DelegationStep.printFailed, error: 'No printer is set up.');
      await tester.pumpAndSettle();
      expect(
        colorOf(tester, l10n.delegationTestFailed('No printer is set up.')),
        PosTokens.lossInk,
      );

      jobs.failure = StateError('Ditto is not open');
      await send();
      await tester.pumpAndSettle();
      expect(find.textContaining('Ditto is not open'), findsOneWidget);
      expect(measured, [
        for (final outcome in [
          'no_answer',
          'printed',
          'not_printed',
          'not_sent',
        ])
          'delegation_test_print $outcome',
      ]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a computer seen twice can be told apart and removed', (
      tester,
    ) async {
      devices.add(Device(id: 'old1-2', deviceName: 'windows'));
      addTearDown(() => devices.removeWhere((d) => d.id == 'old1-2'));
      registerFallbackValue(devices.first);
      when(
        () => db.upsertDevice(any()),
      ).thenAnswer((call) async => call.positionalArguments.single as Device);
      when(
        () => box.remove(key: any(named: 'key')),
      ).thenAnswer((_) async => true);
      await pump(tester);
      expect(find.text('windows · office'), findsOneWidget);
      expect(find.text('windows · old1'), findsOneWidget);

      Future<void> remove(int row) async {
        await tester.tap(find.byTooltip(l10n.delegationRemoveComputer).at(row));
        await tester.pumpAndSettle();
        expect(find.text(l10n.delegationRemoveComputerTitle), findsOneWidget);
        await tester.tap(find.text(l10n.delete));
        await tester.pump();
        await tester.pumpAndSettle();
      }

      await remove(2);
      final gone =
          verify(() => db.upsertDevice(captureAny())).captured.single as Device;
      expect(gone.id, 'old1-2');
      expect(gone.deletedAt, isNotNull);
      expect(
        find.text(l10n.delegationComputerRemoved('windows · old1')),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 7));

      when(() => db.upsertDevice(any())).thenThrow(StateError('offline'));
      await remove(1);
      expect(find.textContaining('offline'), findsWidgets);
      await tester.pumpAndSettle(const Duration(seconds: 7));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('settings closed while a computer is removed: the till stops '
        'sending to it', (tester) async {
      registerFallbackValue(devices.first);
      final saving = Completer<Device>();
      when(() => db.upsertDevice(any())).thenAnswer((_) => saving.future);
      when(
        () => box.remove(key: any(named: 'key')),
      ).thenAnswer((_) async => true);
      await pump(tester);
      await tester.tap(find.byTooltip(l10n.delegationRemoveComputer).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.delete));
      await tester.pump();
      isOpen.value = false;
      await tester.pump();
      saving.complete(devices[1]);
      await tester.pumpAndSettle(const Duration(seconds: 7));
      verify(() => box.remove(key: 'selectedDelegationDeviceId')).called(1);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('another computer chosen while one is removed stays chosen', (
      tester,
    ) async {
      registerFallbackValue(devices.first);
      final saving = Completer<Device>();
      when(() => db.upsertDevice(any())).thenAnswer((_) => saving.future);
      when(
        () => box.remove(key: any(named: 'key')),
      ).thenAnswer((_) async => true);
      await pump(tester);
      await tester.tap(find.byTooltip(l10n.delegationRemoveComputer).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.delete));
      await tester.pump();
      isOpen.value = false;
      await tester.pump();
      // Chosen after settings was opened again.
      when(() => box.selectedDelegationDeviceId()).thenReturn('office');
      saving.complete(devices[1]);
      await tester.pumpAndSettle(const Duration(seconds: 7));
      verify(() => db.upsertDevice(any())).called(1);
      verifyNever(() => box.remove(key: 'selectedDelegationDeviceId'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('settings closed while a computer is saved: the till names the '
        'new one', (tester) async {
      final saving = Completer<void>();
      when(
        () => box.writeString(
          key: 'selectedDelegationDeviceId',
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) => saving.future);
      await pump(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TransactionDelegationSettings)),
      );
      final target = container.listen(delegationTargetProvider, (_, _) {});
      addTearDown(target.close);
      expect(target.read()?.id, 'counter');
      await tester.tap(find.text('windows'));
      await tester.pump();
      isOpen.value = false;
      await tester.pump();
      when(() => box.selectedDelegationDeviceId()).thenReturn('office');
      saving.complete();
      await tester.pumpAndSettle();
      expect(target.read()?.id, 'office');
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('no other computer: says what to do', (tester) async {
      await pump(tester, load: () async => const []);
      expect(find.text(l10n.delegationNoComputers), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a till with no id yet says so in amber', (tester) async {
      when(() => box.getThisDeviceId()).thenReturn(null);
      await pump(tester, settle: false);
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

    testWidgets('technical names stay out of the way; a failed list is red', (
      tester,
    ) async {
      await pump(
        tester,
        load: () async => throw 'offline',
        dittoName: 'till-2-ditto',
      );
      final ditto = l10n.printDelegationDeviceName('till-2-ditto');
      expect(find.text(ditto), findsNothing);
      await tester.tap(find.text(l10n.delegationDeviceDetails));
      await tester.pumpAndSettle();
      expect(colorOf(tester, ditto), PosTokens.ink3);
      expect(
        colorOf(tester, l10n.printDelegationLoadDevicesError('offline')),
        PosTokens.lossInk,
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a phone picks a computer too, but does not print for others', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Front counter'), findsOneWidget);
      expect(find.text(l10n.delegationNameComputer), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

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

  group('a receipt another till sent here', () {
    late _System system;
    setUp(() => system = _System());

    Future<void> finished(
      WidgetTester tester,
      DelegationStep step, {
      String? from = 'Till 2',
      String? reason,
    }) async {
      EventBus().fire(
        DelegationFinishedEvent(
          jobId: 'j1',
          step: step,
          from: from,
          reason: reason,
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump();
      }
    }

    Future<void> open(WidgetTester tester) async {
      desktop(tester);
      await tester.pumpWidget(
        DelegationNotificationListener(
          notifications: system,
          child: app(const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('printed: one quiet line that leaves by itself', (
      tester,
    ) async {
      await open(tester);
      await finished(tester, DelegationStep.printed);
      expect(find.text(l10n.delegationHerePrinted('Till 2')), findsOneWidget);
      expect(find.textContaining(l10n.delegationBannerTapToOpen), findsNothing);
      expect(system.shown, isEmpty);

      await finished(tester, DelegationStep.printed, from: null);
      expect(find.text(l10n.delegationHerePrinted('Till 2')), findsNothing);
      final unnamed = l10n.delegationHerePrinted(l10n.delegationOtherTill);
      expect(find.text(unnamed), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(find.text(unnamed), findsNothing);
    });

    testWidgets('not printed: a banner says why and can be closed', (
      tester,
    ) async {
      await open(tester);
      await finished(tester, DelegationStep.printFailed, reason: 'No paper.');
      final title = l10n.delegationHereNotPrinted('Till 2');
      expect(find.text(title), findsOneWidget);
      expect(
        find.text('No paper.\n${l10n.delegationBannerTapToOpen}'),
        findsOneWidget,
      );
      expect(system.shown, [(title, 'No paper.')]);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump();
      expect(find.text(title), findsNothing);
    });

    testWidgets('RRA may have it: says to check, and opens the list', (
      tester,
    ) async {
      system.failure = StateError('not allowed');
      await open(tester);
      await finished(tester, DelegationStep.signUnknown, reason: 'lost');
      final page = EventBus().on<OpenDashboardPageEvent>().first;
      await tester.tap(find.textContaining(l10n.delegationTillUnknown));
      await tester.pump();
      expect((await page).page, 'delegations');
      expect(find.textContaining(l10n.delegationTillUnknown), findsNothing);
    });

    testWidgets('with no navigator yet the banner is a toast', (tester) async {
      await tester.pumpWidget(
        OverlaySupport.global(
          child: DelegationNotificationListener(
            notifications: system,
            child: const MaterialApp(home: Scaffold()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await finished(tester, DelegationStep.printed);
      await finished(tester, DelegationStep.signFailed, reason: 'No TIN.');
      await tester.pumpAndSettle();
      expect(find.byType(FlipperMessageCard), findsOneWidget);
      expect(find.text('No TIN.'), findsOneWidget);
      // The toast leaves by itself; its timer only starts once it is shown.
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(find.text('No TIN.'), findsNothing);
    });
  });
}
