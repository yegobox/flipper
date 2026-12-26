import 'dart:async';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_services/desktop_device_registration.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/cron_service.dart';
import 'package:flipper_services/event_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/login_event.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/desktop_device_registration_test.dart
//
// One computer showed up many times in the list of devices.

class _Box extends Mock implements LocalStorage {}

class _Db extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _Cron extends Mock implements CronService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Box box;
  late _Db db;
  late Map<String, Device> rows;
  String? id;
  String? branch;

  setUpAll(() => registerFallbackValue(Device(id: 'any')));

  setUp(() {
    DesktopDeviceRegistration.debugReset();
    id = null;
    branch = 'b1';
    rows = {};
    box = _Box();
    db = _Db();
    when(() => box.getUserId()).thenReturn('owner');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.getBranchId()).thenAnswer((_) => branch);
    when(() => box.getUserPhone()).thenReturn(null);
    when(() => box.getDefaultApp()).thenReturn(null);
    when(() => box.getThisDeviceId()).thenAnswer((_) => id);
    when(
      () => box.writeString(
        key: 'thisDeviceId',
        value: any(named: 'value'),
      ),
    ).thenAnswer((call) async => id = call.namedArguments[#value] as String);
    when(
      () => db.getDevices(businessId: 'biz'),
    ).thenAnswer((_) async => rows.values.toList());
    when(() => db.upsertDevice(any())).thenAnswer((call) async {
      final device = call.positionalArguments.single as Device;
      return rows[device.id] = device;
    });
  });

  DesktopDeviceRegistration registration() =>
      DesktopDeviceRegistration(box: box, db: db, version: () async => '1.0');

  test('startup and login at the same time make one row', () async {
    await Future.wait([registration().register(), registration().register()]);
    expect(rows.keys, [id]);
    expect(rows.values.single.defaultApp, 'POS');
  });

  test('never takes the row of another computer of the same person', () async {
    rows['other'] = Device(id: 'other', userId: 'owner', deviceName: 'windows');
    await registration().register();
    expect(id, isNot('other'));
    expect(rows, hasLength(2));
  });

  test(
    'keeps its name in another branch, and comes back when removed',
    () async {
      id = 'd1';
      rows['d1'] = Device(
        id: 'd1',
        branchId: 'b1',
        friendlyName: 'Front counter',
        deletedAt: DateTime(2026),
      );
      branch = 'b2';
      await registration().register();
      final row = rows.values.single;
      expect(
        (row.branchId, row.friendlyName, row.deletedAt),
        ('b2', 'Front counter', null),
      );
    },
  );

  test('a save that fails keeps the id for the next try', () async {
    when(() => db.upsertDevice(any())).thenThrow(StateError('offline'));
    await registration().register();
    final first = id;
    expect(first, isNotNull);
    when(() => db.upsertDevice(any())).thenAnswer((call) async {
      final device = call.positionalArguments.single as Device;
      return rows[device.id] = device;
    });
    await registration().register();
    expect(rows.keys, [first]);
  });

  test('waits for a branch; a shared id is replaced', () async {
    branch = null;
    await registration().register();
    verifyNever(() => db.upsertDevice(any()));
    branch = 'b1';
    id = 'shared';
    await registration().takeNewId();
    expect(id, isNot('shared'));
    expect(rows.keys, [id]);
  });

  testWidgets('one that hangs does not hold up the next', (tester) async {
    DesktopDeviceRegistration.debugReset();
    id = 'd1';
    var hangs = true;
    when(() => db.getDevices(businessId: 'biz')).thenAnswer(
      (_) => hangs ? Completer<List<Device>>().future : Future.value(const []),
    );
    final stuck = registration().register();
    await tester.pump(const Duration(seconds: 1));
    hangs = false;
    final next = registration().register();
    await tester.pump(const Duration(seconds: 28));
    expect(rows, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await stuck;
    await next;
    expect(rows.keys, ['d1']);
  });

  group('QR login', () {
    final login = LoginData.fromMap({
      'userId': 'owner',
      'phone': '078',
      'linkingCode': '7',
    });

    test('saves a phone once', () async {
      Device? known;
      when(
        () => db.getDevice(phone: '078', linkingCode: '7'),
      ).thenAnswer((_) async => known);
      when(
        () => db.create<Device>(data: any(named: 'data')),
      ).thenAnswer((call) => known = call.namedArguments[#data] as Device);
      for (var i = 0; i < 2; i++) {
        await savePhoneAfterQrLogin(
          login,
          db: db,
          version: () async => '1.0',
          isPhone: true,
        );
      }
      verify(() => db.create<Device>(data: any(named: 'data'))).called(1);
      expect(known!.userId, 'owner');
    });

    test('on a computer looks nothing up, and startup registers it', () async {
      await getIt.reset();
      addTearDown(getIt.reset);
      final strategies = _Strategies();
      final cron = _Cron();
      when(() => strategies.current).thenReturn(db);
      when(cron.setupDelegationMonitoringIfNeeded).thenAnswer((_) async {});
      when(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => box.writeBool(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenThrow(StateError('far enough'));
      getIt.registerSingleton<LocalStorage>(box);
      getIt.registerSingleton<SyncStrategy>(
        strategies,
        instanceName: 'strategy',
      );
      getIt.registerSingleton<CronService>(cron);

      final events = EventService(userId: 'owner');
      await events.processLoginEvent(login.toMap(), 'login');
      events.dispose();
      verifyNever(
        () => db.getDevice(
          phone: any(named: 'phone'),
          linkingCode: any(named: 'linkingCode'),
        ),
      );

      branch = null;
      when(() => box.getBusinessId()).thenReturn(null);
      when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
      await AppService().completePostLoginLocalSetup();
      verify(() => box.getBranchId()).called(greaterThan(0));
      verify(cron.setupDelegationMonitoringIfNeeded).called(1);
    });
  });
}
