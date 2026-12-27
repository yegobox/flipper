import 'dart:async';

import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart'
    show delegationStoreProvider;
import 'package:flipper_dashboard/features/delegations/delegation_measure.dart';
import 'package:flipper_dashboard/features/delegations/delegation_notification_listener.dart';
import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/features/delegations/open_sent_receipt.dart';
import 'package:flipper_dashboard/features/delegations/sent_receipt_card.dart';
import 'package:flipper_dashboard/features/delegations/sent_receipt_state.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

// flutter test test/features/delegations/sent_receipts_test.dart
//
// After Pay, a receipt sent to another computer was never heard of again: the
// cashier could not tell a printed one from a lost one.

class _Jobs extends Fake implements DittoDelegationJobStore {
  final retried = <String>[];
  final movedTo = <String>[];
  final answers = <bool>[];
  bool works = true;
  DelegationJob? current;
  final _changes = StreamController<DelegationJob?>.broadcast();

  @override
  Stream<DelegationJob?> watchJob(String id) =>
      _changes.stream.where((job) => job == null || job.id == id);

  void fail() => _changes.addError(StateError('Ditto closed'));
  void say(DelegationJob? job) => _changes.add(current = job);

  @override
  Future<DelegationJob?> read(String id) async => current;

  @override
  Future<bool> retry(String id) async {
    if (!works) throw StateError('no store');
    retried.add(id);
    return true;
  }

  @override
  Future<bool> sendTo(DelegationJob job, String deviceId) async {
    if (works) movedTo.add(deviceId);
    return works;
  }

  @override
  Future<bool> answerUnknown(DelegationJob job, {required bool hasIt}) async {
    answers.add(hasIt);
    return works;
  }
}

class _Stations extends Fake implements PrinterStationStore {
  @override
  Stream<List<PrinterStation>> watch(String branchId) => Stream.value(const []);
}

DelegationJob _job(
  DelegationStep? step, {
  bool printOnly = true,
  String? status,
  Map<String, dynamic> extra = const {},
}) {
  final job = DelegationJob({
    '_id': 'j1',
    'branchId': 'b1',
    'receiptType': 'NS',
    'delegatedAt': 'now',
    if (printOnly) 'kind': DelegationJob.printKind,
  });
  return DelegationJob({
    ...job.doc,
    'step': step?.name,
    'stepFor': 'now',
    'status': status ?? (step == null ? '' : job.statusFor(step)),
    ...extra,
  });
}

void main() {
  final l10n = FlipperL10n.current;
  late _Jobs jobs;
  late List<(String, Map<String, Object>)> measured;
  late List<DelegationJob> laidOut;
  var failDevices = false;

  setUp(() async {
    await getIt.reset();
    final box = MockBox();
    when(
      () => box.readString(key: 'selectedDelegationDeviceName'),
    ).thenReturn('Front counter');
    when(() => box.selectedDelegationDeviceId()).thenReturn('counter');
    when(() => box.getThisDeviceId()).thenReturn('this-till');
    getIt.registerSingleton<LocalStorage>(box);
    jobs = _Jobs();
    measured = [];
    laidOut = [];
    failDevices = false;
  });
  tearDown(() async => getIt.reset());

  Future<void> open(WidgetTester tester, {Size size = const Size(1280, 800)}) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          delegationStoreProvider.overrideWithValue(jobs),
          delegationMeasureProvider.overrideWithValue(
            (event, properties) => measured.add((event, properties)),
          ),
          sentReceiptPdfProvider.overrideWithValue((job) async {
            laidOut.add(job);
            throw Exception('no font');
          }),
          printerStationStoreProvider.overrideWithValue(_Stations()),
          devicesForBranchProvider(branchId: 'b1').overrideWith(
            (ref) async => failDevices
                ? throw 'offline'
                : [
                    Device(id: 'this-till', deviceName: 'macos'),
                    Device(
                      id: 'office',
                      deviceName: 'windows',
                      friendlyName: 'Office',
                    ),
                  ],
          ),
        ],
        child: DelegationNotificationListener(
          child: MaterialApp(
            navigatorKey: StackedService.navigatorKey,
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: const Scaffold(body: Text('till')),
          ),
        ),
      ),
    );
  }

  Future<void> send(
    WidgetTester tester, {
    String? jobId = 'j1',
    String to = 'counter',
    Future<void> Function()? sendAgain,
  }) async {
    EventBus().fire(
      ReceiptSentAwayEvent(jobId: jobId, toDeviceId: to, sendAgain: sendAgain),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> say(WidgetTester tester, DelegationJob? job) async {
    jobs.say(job);
    await tester.pump();
    await tester.pump();
  }

  Future<void> press(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('sending, printing, printed, and out of the way', (tester) async {
    await open(tester);
    await send(tester);
    expect(
      find.text(l10n.delegationTillSending('Front counter')),
      findsOneWidget,
    );
    await say(tester, null);
    await say(tester, _job(DelegationStep.received));
    expect(
      find.text(l10n.delegationTillPrinting('Front counter')),
      findsOneWidget,
    );
    await say(tester, _job(DelegationStep.printed));
    expect(
      find.text(l10n.delegationTillPrinted('Front counter')),
      findsOneWidget,
    );
    expect(measured.single.$1, 'delegated_receipt');
    expect(measured.single.$2, {
      'outcome': 'printed',
      'job': 'print_only',
      'seconds': isA<int>(),
    });
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byType(SentReceiptCard), findsNothing);
  });

  testWidgets('no answer in 10 seconds: another computer, or a PDF', (
    tester,
  ) async {
    await open(tester);
    await send(tester);
    await say(tester, _job(DelegationStep.sent));
    await tester.pump(const Duration(seconds: 9));
    expect(find.text(l10n.delegationSendOther), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.text(l10n.delegationTillNoAnswer('Front counter')),
      findsOneWidget,
    );

    await press(tester, l10n.delegationOpenPdf);
    expect(laidOut.single.id, 'j1');

    // Closed without a choice.
    await press(tester, l10n.delegationSendOther);
    await tester.pumpAndSettle();
    await press(tester, l10n.cancel);
    await tester.pumpAndSettle();
    expect(jobs.movedTo, isEmpty);

    // It moved on while they were choosing.
    jobs.works = false;
    await press(tester, l10n.delegationSendOther);
    await tester.pumpAndSettle();
    await press(tester, 'Office');
    await tester.pumpAndSettle();
    expect(find.text(l10n.delegationRetryError), findsOneWidget);

    jobs.works = true;
    await press(tester, l10n.delegationSendOther);
    await tester.pumpAndSettle();
    await press(tester, 'Office');
    await tester.pumpAndSettle();
    expect(jobs.movedTo, ['office']);
    await say(tester, _job(DelegationStep.sent));
    expect(find.text(l10n.delegationTillSending('Office')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the computer that signs is off: wait, never send again', (
    tester,
  ) async {
    await open(tester);
    await send(tester);
    await say(tester, _job(DelegationStep.sent, printOnly: false));
    await tester.pump(const Duration(seconds: 11));
    expect(find.text(l10n.delegationTillSignWaits), findsOneWidget);
    expect(find.text(l10n.delegationSendOther), findsNothing);
    expect(find.text(l10n.delegationOpenPdf), findsNothing);
    // Back again.
    await say(tester, _job(DelegationStep.signing, printOnly: false));
    expect(
      find.text(l10n.delegationTillPrinting('Front counter')),
      findsOneWidget,
    );
    await say(
      tester,
      _job(
        DelegationStep.signFailed,
        printOnly: false,
        extra: {'keepsTrying': true},
      ),
    );
    expect(
      find.text(l10n.delegationTillRraWaits('Front counter')),
      findsOneWidget,
    );
    expect(find.text(l10n.delegationSendOther), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('RRA said no: the reason, and another computer', (tester) async {
    await open(tester);
    await send(tester, to: 'somewhere');
    await say(
      tester,
      _job(
        DelegationStep.signFailed,
        printOnly: false,
        extra: {'errorMessage': 'Must be a valid TIN'},
      ),
    );
    expect(find.text('Must be a valid TIN'), findsOneWidget);
    expect(find.text(l10n.delegationSendOther), findsOneWidget);
    expect(measured.single.$2['job'], 'sign_and_print');
  });

  testWidgets('no paper: print again', (tester) async {
    await open(tester);
    await send(tester);
    final failed = _job(
      DelegationStep.printFailed,
      extra: {'errorMessage': 'Out of paper'},
    );
    await say(tester, failed);
    expect(
      find.text(l10n.delegationTillNotPrinted('Front counter')),
      findsOneWidget,
    );
    await press(tester, l10n.delegationOpenPdf);
    expect(laidOut.single.id, 'j1');
    jobs.works = false;
    await press(tester, l10n.delegationPrintAgain);
    expect(find.text(l10n.delegationRetryError), findsOneWidget);
    jobs.works = true;
    await press(tester, l10n.delegationPrintAgain);
    expect(jobs.retried, ['j1']);
    await say(
      tester,
      DelegationJob({...failed.doc, 'status': DelegationJob.printQueued}),
    );
    expect(
      find.text(l10n.delegationTillSending('Front counter')),
      findsOneWidget,
    );
    // The message about the PDF has a close button too.
    await tester.tap(
      find.descendant(
        of: find.byType(SentReceiptCard),
        matching: find.byIcon(Icons.close_rounded),
      ),
    );
    await tester.pump();
    expect(find.byType(SentReceiptCard), findsNothing);
  });

  testWidgets('nobody knows if RRA signed it: check', (tester) async {
    await open(tester);
    await send(tester);
    await say(tester, _job(DelegationStep.signUnknown, printOnly: false));
    expect(find.text(l10n.delegationTillUnknown), findsOneWidget);
    await press(tester, l10n.delegationCheck);
    await tester.pumpAndSettle();
    await press(tester, l10n.delegationCheckRraHasIt);
    await tester.pumpAndSettle();
    expect(jobs.answers, [true]);
    await say(tester, _job(DelegationStep.confirmed, printOnly: false));
    expect(find.byType(SentReceiptCard), findsNothing);
  });

  testWidgets('not even sent: send again', (tester) async {
    await open(tester);
    var tries = 0;
    await send(
      tester,
      jobId: null,
      sendAgain: () async {
        if (++tries == 1) throw StateError('no store');
      },
    );
    expect(find.text(l10n.delegationTillNotSent), findsOneWidget);
    await press(tester, l10n.delegationSendAgain);
    expect(find.text(l10n.delegationRetryError), findsOneWidget);
    await press(tester, l10n.delegationSendAgain);
    expect(find.byType(SentReceiptCard), findsNothing);
    expect(measured.single.$2['outcome'], 'notSent');
  });

  testWidgets('a phone shows them at the top, the last three', (tester) async {
    await open(tester, size: const Size(360, 640));
    for (final id in ['a', 'b', 'c', 'd', 'd']) {
      await send(tester, jobId: id);
    }
    expect(find.byType(SentReceiptCard), findsNWidgets(3));
    expect(
      tester.getTopLeft(find.byType(SentReceiptCard).first).dy,
      lessThan(40),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('one that was not sent stays until there is room for it', (
    tester,
  ) async {
    await open(tester);
    await send(tester, jobId: null, sendAgain: () async {});
    for (final id in ['a', 'b', 'c', 'd']) {
      await send(tester, jobId: id);
    }
    expect(find.byType(SentReceiptCard), findsNWidgets(3));
    expect(find.text(l10n.delegationTillNotSent), findsNothing);
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pump();
    expect(find.text(l10n.delegationTillNotSent), findsOneWidget);
    expect(find.byType(SentReceiptCard), findsNWidgets(3));
    await tester.pumpWidget(const SizedBox());
  });

  test('analytics that never started does not matter to the receipt', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(delegationMeasureProvider)('delegated_receipt', const {});
    await pumpEventQueue();
  });

  test('an older version there only changes the status', () {
    SentReceiptState of(String status, {bool silent = false}) =>
        SentReceiptState.of(
          _job(DelegationStep.sent, printOnly: false, status: status),
          silent: silent,
        );
    expect(of('delegated'), SentReceiptState.sending);
    expect(of('processing'), SentReceiptState.printing);
    expect(of('processing', silent: true), SentReceiptState.noAnswer);
    expect(of('completed'), SentReceiptState.printed);
    // It does not say whether RRA has it.
    expect(of('failed'), SentReceiptState.unknown);
  });

  testWidgets('it can no longer be followed: the last word stays', (
    tester,
  ) async {
    await open(tester);
    await send(tester);
    await say(tester, _job(DelegationStep.received));
    jobs.fail();
    await tester.pump();
    expect(
      find.text(l10n.delegationTillPrinting('Front counter')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the list of computers does not load: says so', (tester) async {
    failDevices = true;
    await open(tester);
    await send(tester);
    await say(tester, _job(DelegationStep.sent));
    await tester.pump(const Duration(seconds: 11));
    await press(tester, l10n.delegationSendOther);
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.printDelegationLoadDevicesError('offline')),
      findsOneWidget,
    );
    await press(tester, l10n.cancel);
    await tester.pumpAndSettle();
    expect(jobs.movedTo, isEmpty);
  });

  testWidgets('a message opens above the card, not over it', (tester) async {
    await open(tester);
    await send(tester);
    await tester.pump();
    showFlipperMessage(tester.element(find.text('till')), 'Saved');
    await tester.pumpAndSettle();
    final message = find.ancestor(
      of: find.text('Saved'),
      matching: find.byType(SnackBar),
    );
    expect(message, findsOneWidget);
    expect(
      tester.getRect(find.text('Saved')).bottom,
      lessThan(tester.getRect(find.byType(SentReceiptCard)).top),
    );

    // With the last card closed, nothing stays reserved.
    await tester.tap(
      find.descendant(
        of: find.byType(SentReceiptCard),
        matching: find.byIcon(Icons.close_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SentReceiptCard), findsNothing);
    expect(FlipperMessageLayout.reservedHeight.value, 0);
    await send(tester);
    await tester.pumpAndSettle();
    expect(FlipperMessageLayout.reservedHeight.value, greaterThan(0));

    // On a phone the cards are at the top, so messages keep the bottom.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(FlipperMessageLayout.reservedHeight.value, 0);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  test('a PDF is only made of a finished receipt', () async {
    final strategy = MockSyncStrategy();
    when(
      () => strategy.getStrategy(Strategy.capella),
    ).thenReturn(MockDatabaseSync());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    final container = ProviderContainer(
      overrides: [delegationStoreProvider.overrideWithValue(jobs)],
    );
    addTearDown(container.dispose);
    final layOut = container.read(sentReceiptPdfProvider);
    await expectLater(
      layOut(_job(DelegationStep.sent, printOnly: false)),
      throwsArgumentError,
    );
  });
}
