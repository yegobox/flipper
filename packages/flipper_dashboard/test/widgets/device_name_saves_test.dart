import 'dart:async';

import 'package:flipper_dashboard/widgets/device_name_saves.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../test_helpers/mocks.dart';

/// Print delegation device-name saves, shared by every open Settings screen.
void main() {
  setUp(DeviceNameSaves.debugReset);

  test('a later save waits, so the newer name lands last', () async {
    final first = Completer<void>();
    final landed = <String>[];

    final a = DeviceNameSaves.run('dev-1', 'Old till', () async {
      await first.future;
      landed.add('Old till');
    });
    final b = DeviceNameSaves.run('dev-1', 'Front till', () async {
      landed.add('Front till');
    });
    await pumpEventQueue();
    expect(landed, isEmpty, reason: 'B must not overtake A');

    first.complete();
    await Future.wait([a, b]);
    expect(landed, ['Old till', 'Front till']);
    expect(DeviceNameSaves.saved.value, (
      deviceId: 'dev-1',
      name: 'Front till',
    ));
  });

  test('a panel opening mid-save waits for it before reading', () async {
    final gate = Completer<void>();
    var done = false;
    unawaited(DeviceNameSaves.run('dev-1', 'Bar till', () => gate.future));

    final read = DeviceNameSaves.settled('dev-1').then((_) => done = true);
    await pumpEventQueue();
    expect(done, isFalse);
    gate.complete();
    await read;
    expect(done, isTrue);
  });

  test(
    'a failed save reaches its caller and does not block the next',
    () async {
      final failed = DeviceNameSaves.run('dev-1', 'A', () async {
        throw StateError('offline');
      });
      await expectLater(failed, throwsStateError);
      expect(DeviceNameSaves.saved.value, isNull);

      await DeviceNameSaves.run('dev-1', 'B', () async {});
      expect(DeviceNameSaves.saved.value?.name, 'B');
    },
  );

  test('other devices are not queued behind it', () async {
    final gate = Completer<void>();
    unawaited(DeviceNameSaves.run('dev-1', 'A', () => gate.future));
    await DeviceNameSaves.run('dev-2', 'B', () async {});
    expect(DeviceNameSaves.saved.value?.deviceId, 'dev-2');
    gate.complete();
  });

  test(
    'saving an admin PIN with nobody signed in fails, not "saved"',
    () async {
      final box = MockBox();
      when(() => box.getUserId()).thenReturn(null);
      when(() => box.getBusinessId()).thenReturn('biz-1');
      if (getIt.isRegistered<LocalStorage>()) getIt.unregister<LocalStorage>();
      getIt.registerSingleton<LocalStorage>(box);
      addTearDown(() => getIt.unregister<LocalStorage>());

      final settings = SettingsService();
      await expectLater(
        settings.setAdminPin(pin: '1234', businessId: 'biz-1'),
        throwsStateError,
      );
      expect(settings.isAdminPinEnabled, isFalse);
    },
  );
}
