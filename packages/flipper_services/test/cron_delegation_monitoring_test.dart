import 'dart:async';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_services/cron_service.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flipper_services/delegation_receiver.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/printer_station_announcer.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flipper_services/printers/printer_directory.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/cron_delegation_monitoring_test.dart
//
// After a branch switch this computer kept watching the old branch's receipts.

class _Box extends Mock implements LocalStorage {}

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _Receiver extends Fake implements DelegationReceiver {
  final calls = <String>[];
  Object? failOnce;
  @override
  bool canLeave = true;

  @override
  Future<void> listen({
    required String branchId,
    required String deviceId,
  }) async {
    final error = failOnce;
    failOnce = null;
    if (error != null) throw error;
    calls.add('$branchId/$deviceId');
  }

  @override
  Future<void> stop() async => calls.add('stop');
}

class _Announcer extends Fake implements PrinterStationAnnouncer {
  final calls = <String>[];
  @override
  void start({required String branchId, required String deviceId}) =>
      calls.add('$branchId/$deviceId');
  @override
  void stop() => calls.add('stop');
}

class _Cron extends CronService {
  final receiver = _Receiver();
  final announcer = _Announcer();
  @override
  PrinterStationAnnouncer buildAnnouncer() => announcer;
  PrinterStationAnnouncer realAnnouncer() => super.buildAnnouncer();

  @override
  bool get dittoReady => true;
  @override
  Object? openDitto = Object();
  @override
  DelegationReceiver buildReceiver() => receiver;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Box box;
  late _Capella capella;

  setUp(() async {
    await getIt.reset();
    registerFallbackValue(Strategy.capella);
    box = _Box();
    final strategies = _Strategies();
    when(() => strategies.getStrategy(any())).thenReturn(capella = _Capella());
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getThisDeviceId()).thenReturn('d1');
    when(() => box.selectedDelegationDeviceId()).thenReturn(null);
  });
  tearDown(getIt.reset);

  test('watches once, again after a branch switch, and stops', () async {
    final cron = _Cron();
    await cron.setupDelegationMonitoringIfNeeded();
    await cron.setupDelegationMonitoringIfNeeded();
    when(() => box.getBranchId()).thenReturn('b2');
    await cron.setupDelegationMonitoringIfNeeded();
    cron.dispose();
    cron.dispose();
    expect(cron.receiver.calls, ['b1/d1', 'b2/d1', 'stop']);
    expect(cron.announcer.calls, ['b1/d1', 'b2/d1', 'stop']);
  });

  test('a start that failed is tried again', () async {
    final cron = _Cron()..receiver.failOnce = StateError('Ditto closing');
    await cron.setupDelegationMonitoringIfNeeded();
    await cron.setupDelegationMonitoringIfNeeded();
    expect(cron.receiver.calls, ['b1/d1']);
  });

  test('follows a branch switch, a new login, and a failed start', () async {
    final cron = _Cron();
    await cron.followDelegationBranch();
    expect(cron.receiver.calls, isEmpty, reason: 'not started yet');

    await cron.setupDelegationMonitoringIfNeeded();
    await cron.followDelegationBranch();
    when(() => box.getBranchId()).thenReturn('b2');
    cron.receiver.failOnce = StateError('Ditto closing');
    await cron.followDelegationBranch();
    await cron.followDelegationBranch();
    expect(cron.receiver.calls, ['b1/d1', 'b2/d1']);

    // Logged out, then in again on the same branch.
    when(() => box.getBranchId()).thenReturn(null);
    await cron.followDelegationBranch();
    when(() => box.getBranchId()).thenReturn('b2');
    cron.openDitto = Object();
    await cron.followDelegationBranch();
    expect(cron.receiver.calls, ['b1/d1', 'b2/d1', 'b2/d1']);
    cron.dispose();
  });

  test('the real announcer names the saved printer, asking no OS', () {
    debugPrinterLister = () => fail('asked the OS');
    addTearDown(debugResetPrinterDirectory);
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.readString(key: 'defaultPrinter')).thenReturn('POS-80');
    when(() => box.A4()).thenReturn(false);
    final printer = CronService().buildAnnouncer().printer();
    expect((printer.name, printer.hasProblem), ('POS-80', false));
  });

  test('in local mode it does not offer to print for others', () async {
    LocalMode.debugSet(true);
    addTearDown(() => LocalMode.debugSet(false));
    final cron = _Cron();
    await cron.setupDelegationMonitoringIfNeeded();
    expect(cron.announcer.calls, isEmpty);
  });

  test('without Ditto it waits for the next try', () async {
    // The real one, with no Ditto open.
    await CronService().setupDelegationMonitoringIfNeeded();
    verifyNever(() => box.getThisDeviceId());
  });

  test(
    'the real receiver serves the open branch and says how jobs went',
    () async {
      final receiver = CronService().buildReceiver();
      expect(receiver.store, isA<DittoDelegationJobStore>());
      expect(receiver.work, isA<TaxControllerReceiptWork>());
      expect(receiver.canServeBranch('b1'), isTrue);
      expect(receiver.canServeBranch('b2'), isFalse);
      await expectLater(receiver.store.read('x'), throwsStateError);

      final job = DelegationJob({
        '_id': 'sale-1',
        'branchId': 'b1',
        'kind': DelegationJob.printKind,
        'sentFrom': 'd2',
        'delegatedAt': '2026-12-25T08:00:00',
        'errorMessage': 'No paper.',
      });
      when(() => capella.getDevicesByBranch(branchId: 'b1')).thenAnswer(
        (_) async => [
          Device(id: 'd2', deviceName: 'macos', friendlyName: 'Till 2'),
        ],
      );
      var told = EventBus().on<DelegationFinishedEvent>().first;
      await receiver.onFinished!(job, DelegationStep.printFailed);
      final event = await told;
      expect((event.jobId, event.step), ('sale-1', DelegationStep.printFailed));
      expect((event.from, event.reason), ('Till 2', 'No paper.'));

      // Not knowing who sent it is no reason to stay silent.
      when(
        () => capella.getDevicesByBranch(branchId: 'b1'),
      ).thenThrow(StateError('Ditto is not open'));
      told = EventBus().on<DelegationFinishedEvent>().first;
      await receiver.onFinished!(job, DelegationStep.printed);
      expect((await told).from, isNull);
    },
  );

  test('an id another computer uses too is given up', () async {
    String? id = 'd1';
    when(() => box.getThisDeviceId()).thenAnswer((_) => id);
    when(() => box.getUserId()).thenReturn(null);
    when(
      () => box.writeString(
        key: 'thisDeviceId',
        value: any(named: 'value'),
      ),
    ).thenAnswer((call) async => id = call.namedArguments[#value] as String);
    when(
      () => (getIt<SyncStrategy>(instanceName: 'strategy') as _Strategies)
          .current,
    ).thenReturn(capella);
    final cron = _Cron();
    await cron.setupDelegationMonitoringIfNeeded();
    final giveUp = cron.realAnnouncer().onSharedId!;
    cron.receiver.canLeave = false;
    await giveUp();
    expect(id, 'd1', reason: 'not in the middle of a receipt');

    cron.receiver.canLeave = true;
    await giveUp();
    expect(id, isNot('d1'));
    expect(cron.receiver.calls, ['b1/d1', 'stop', 'b1/$id']);
  });

  group('while it waits for its new id', () {
    late String id;
    late Completer<void> saving;
    late _Cron cron;
    late Future<void> leaving;

    setUp(() async {
      id = 'd1';
      saving = Completer();
      when(() => box.getThisDeviceId()).thenAnswer((_) => id);
      when(() => box.getUserId()).thenReturn(null);
      when(
        () => box.writeString(
          key: 'thisDeviceId',
          value: any(named: 'value'),
        ),
      ).thenAnswer((call) async {
        await saving.future;
        id = call.namedArguments[#value] as String;
      });
      when(
        () => (getIt<SyncStrategy>(instanceName: 'strategy') as _Strategies)
            .current,
      ).thenReturn(capella);
      cron = _Cron();
      await cron.setupDelegationMonitoringIfNeeded();
      leaving = cron.leaveSharedId();
      await pumpEventQueue();
    });

    test('a branch switch receives nothing under the old one', () async {
      when(() => box.getBranchId()).thenReturn('b2');
      await cron.followDelegationBranch();
      await cron.leaveSharedId();
      expect(cron.receiver.calls, ['b1/d1', 'stop']);
      saving.complete();
      await leaving;
      expect(id, isNot('d1'));
      expect(cron.receiver.calls, ['b1/d1', 'stop', 'b2/$id']);
      expect(cron.announcer.calls, ['b1/d1', 'b2/$id']);
    });

    test('a start that a stop overtakes does not undo it', () async {
      final starting = cron.setupDelegationMonitoringIfNeeded();
      cron.dispose();
      await starting;
      saving.complete();
      await leaving;
      expect(cron.receiver.calls, ['b1/d1', 'stop', 'stop']);
    });

    test('a stop is not undone, but a new start is kept', () async {
      cron.dispose();
      saving.complete();
      await leaving;
      expect(cron.receiver.calls, ['b1/d1', 'stop', 'stop']);

      saving = Completer();
      await cron.setupDelegationMonitoringIfNeeded();
      leaving = cron.leaveSharedId();
      await pumpEventQueue();
      cron.dispose();
      await cron.setupDelegationMonitoringIfNeeded();
      cron.receiver.calls.clear();
      saving.complete();
      await leaving;
      expect(cron.receiver.calls, ['b1/$id']);
    });
  });
}
