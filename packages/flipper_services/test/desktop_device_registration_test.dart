import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_services/desktop_device_registration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/desktop_device_registration_test.dart
//
// One computer showed up many times in the list of devices.

class _Box extends Mock implements LocalStorage {}

class _Db extends Mock implements DatabaseSyncInterface {}

void main() {
  late _Box box;
  late _Db db;
  late Map<String, Device> rows;
  String? id;
  String? branch;

  setUpAll(() => registerFallbackValue(Device(id: 'any')));

  setUp(() {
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
}
