import 'dart:async';

import 'package:flipper_dashboard/features/delegations/delegation_helpers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart';
import 'package:flipper_dashboard/features/delegations/delegation_offline_note.dart';
import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/transaction_delegation.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

// flutter test test/features/delegations/delegation_lists_test.dart
//
// A till could not see what became of the receipts it had sent away.

class _Jobs extends Fake implements DittoDelegationJobStore {
  List<DelegationJob> sent = const [];
  final trouble = StreamController<List<DelegationJob>>();
  final asked = <String>[];
  Object? failure;

  @override
  Stream<List<DelegationJob>> watchSent({
    required String branchId,
    required String sentFrom,
    required DateTime since,
  }) {
    asked.add('$branchId/$sentFrom');
    return failure == null ? Stream.value(sent) : Stream.error(failure!);
  }

  @override
  Stream<List<DelegationJob>> watchTrouble({
    required String branchId,
    required String deviceId,
    required String sentFrom,
    required DateTime since,
  }) => trouble.stream;
}

DelegationJob _job(
  String id,
  DelegationStep step, {
  required DateTime at,
  String? reason,
}) {
  final job = DelegationJob({'kind': DelegationJob.printKind});
  final sentAt = at.toIso8601String();
  return DelegationJob({
    ...job.doc,
    '_id': id,
    'id': id,
    'transactionId': 'txn-$id',
    'branchId': 'b1',
    'receiptType': 'NS',
    'paymentType': 'CASH',
    'subTotal': 1500,
    'customerName': id,
    'delegatedFromDevice': 'till-2',
    'delegatedAt': sentAt,
    'updatedAt': sentAt,
    'step': step.name,
    'stepFor': sentAt,
    'status': job.statusFor(step),
    'errorMessage': reason,
  });
}

void main() {
  final l10n = FlipperL10n.current;
  late MockBox box;
  late _Jobs jobs;

  setUp(() async {
    await getIt.reset();
    box = MockBox();
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getThisDeviceId()).thenReturn('this-till');
    when(() => box.selectedDelegationDeviceId()).thenReturn('counter');
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(true);
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(
      () => box.readString(key: 'selectedDelegationDeviceName'),
    ).thenReturn('Front counter');
    getIt.registerSingleton<LocalStorage>(box);
    jobs = _Jobs();
  });
  tearDown(() async => getIt.reset());

  Widget app(Widget home, List overrides) => ProviderScope(
    overrides: [...overrides],
    child: MaterialApp(
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      home: Scaffold(body: home),
    ),
  );

  testWidgets('a till that sends sees what it sent first, and why one did '
      'not print', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 1000);
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    jobs.sent = [
      _job('Aline', DelegationStep.printed, at: now),
      _job('Eric', DelegationStep.printFailed, at: now, reason: 'No paper'),
    ];
    await tester.pumpWidget(
      app(const DelegationListScreen(), [
        delegationStoreProvider.overrideWithValue(jobs),
        delegationSenderProvider.overrideWithValue('this-till'),
        delegationsProvider.overrideWith(
          (ref) => Stream.value(<TransactionDelegation>[]),
        ),
      ]),
    );
    await tester.pumpAndSettle();
    expect(jobs.asked, ['b1/this-till']);
    expect(find.text('No paper'), findsOneWidget);

    await tester.tap(find.text(l10n.delegationStatusCompleted).first);
    await tester.pumpAndSettle();
    expect(find.text('Aline'), findsOneWidget);
    expect(find.text('Eric'), findsNothing);
    await tester.tap(find.text(l10n.delegationFilterAll).first);

    await tester.tap(find.text(l10n.delegationToPrintHere));
    await tester.pumpAndSettle();
    expect(find.text('Aline'), findsNothing);
    expect(find.text(l10n.delegationEmptyTitle), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one list failing does not hide the other', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 1000);
    addTearDown(tester.view.reset);
    jobs.failure = 'no store';
    await tester.pumpWidget(
      app(const DelegationListScreen(), [
        delegationStoreProvider.overrideWithValue(jobs),
        delegationSenderProvider.overrideWithValue('this-till'),
        delegationsProvider.overrideWith(
          (ref) => Stream.value(<TransactionDelegation>[]),
        ),
      ]),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.errorWithValue('no store')), findsOneWidget);
    await tester.tap(find.text(l10n.delegationToPrintHere));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.delegationEmptyTitle), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a branch switch the lists are read again', (tester) async {
    late WidgetRef screen;
    await tester.pumpWidget(
      app(
        Consumer(
          builder: (_, ref, _) {
            screen = ref;
            ref.watch(sentDelegationsProvider);
            return const SizedBox();
          },
        ),
        [
          delegationStoreProvider.overrideWithValue(jobs),
          delegationSenderProvider.overrideWithValue('this-till'),
        ],
      ),
    );
    await tester.pump();
    when(() => box.getBranchId()).thenReturn('b2');
    refreshDelegations(screen);
    await tester.pump();
    expect(jobs.asked, ['b1/this-till', 'b2/this-till']);
    await tester.pumpWidget(const SizedBox());
  });

  test('one that is signed but has no paper is not called done', () {
    TransactionDelegation job(String status, [DelegationStep? step]) =>
        TransactionDelegation(
          transactionId: 't',
          branchId: 'b1',
          status: status,
          receiptType: 'NS',
          paymentType: 'CASH',
          delegatedFromDevice: 'till-2',
          step: step?.name,
        );
    expect(
      DelegationHelpers.statusOf(job('completed', DelegationStep.printFailed)),
      'failed',
    );
    expect(DelegationHelpers.statusOf(job('completed')), 'completed');
    expect(DelegationHelpers.statusOf(job('print_done')), 'completed');
    expect(DelegationHelpers.statusOf(job('processing')), 'delegated');
    expect(DelegationHelpers.statusOf(job('failed')), 'failed');
    expect(DelegationHelpers.statusOf(job('new one')), 'new one');
  });

  testWidgets('the menu counts only what needs a person', (tester) async {
    final now = DateTime.now();
    final container = ProviderContainer(
      overrides: [
        delegationStoreProvider.overrideWithValue(jobs),
        delegationSenderProvider.overrideWithValue('this-till'),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(delegationTroubleCountProvider, (_, _) {});
    jobs.trouble.add([
      _job('a', DelegationStep.printFailed, at: now),
      _job('b', DelegationStep.sent, at: now),
      _job(
        'c',
        DelegationStep.sent,
        at: now.subtract(const Duration(minutes: 2)),
      ),
    ]);
    await tester.pump();
    await tester.pump();
    expect(sub.read().value, 2);
    jobs.trouble.addError(StateError('no store'));
    await tester.pump(const Duration(seconds: 31));
    expect(sub.read().value, 2);
    container.dispose();

    when(() => box.getBranchId()).thenReturn(null);
    final nobody = ProviderContainer();
    addTearDown(nobody.dispose);
    final none = nobody.listen(delegationTroubleCountProvider, (_, _) {});
    await tester.pump();
    expect(none.read().value, 0);
  });

  testWidgets('before Pay: a note only when that computer is off', (
    tester,
  ) async {
    final start = DateTime(2026, 12, 25, 8);
    final tracker = StationTracker()
      ..update([
        PrinterStation(
          deviceId: 'counter',
          branchId: 'b1',
          printer: 'POS-80',
          at: start.toIso8601String(),
        ),
      ], start);

    Future<void> note(Duration later, {bool sends = true}) async {
      await tester.pumpWidget(
        app(DelegationOfflineNote(key: UniqueKey()), [
          transactionDelegationEnabledProvider.overrideWith((ref) => sends),
          printerStationsProvider('b1').overrideWith(
            (ref) => Stream.value(StationsView(tracker, start.add(later))),
          ),
        ]),
      );
      await tester.pump();
      await tester.pump();
    }

    final said = find.text(l10n.delegationOfflineBeforePay('Front counter'));
    await note(const Duration(seconds: 5));
    expect(said, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await note(const Duration(minutes: 10));
    expect(said, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await note(const Duration(minutes: 10), sends: false);
    expect(said, findsNothing);

    when(() => box.selectedDelegationDeviceId()).thenReturn('');
    await tester.pumpWidget(const SizedBox());
    await note(const Duration(minutes: 10));
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
