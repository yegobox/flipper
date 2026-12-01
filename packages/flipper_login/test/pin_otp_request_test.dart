import 'dart:async';

import 'package:flipper_login/pin_otp_request.dart';
import 'package:flutter_test/flutter_test.dart';

/// Guards the regression fixed in this file's subject: on a new device the
/// PIN step must make exactly one request (the code request) before the code
/// field appears. Don't loosen these to make a new lookup fit in front of it.
void main() {
  late List<String> calls;

  setUp(() => calls = []);

  Future<String?> Function() localPin(String? pin) => () async {
        calls.add('localPin');
        return pin;
      };

  Future<bool> Function(String) probe({required bool offline}) => (_) async {
        calls.add('probe');
        return offline;
      };

  Future<Map<String, dynamic>> Function() requestOtp(
    Map<String, dynamic> reply,
  ) =>
      () async {
        calls.add('requestOtp');
        return reply;
      };

  Future<String?> Function() fetchPin(String? pin) => () async {
        calls.add('fetchPin');
        return pin;
      };

  test('new device: the code request goes out first, with no probe', () async {
    final step = await requestPinOtp<String>(
      localPin: localPin(null),
      shouldForceOffline: probe(offline: false),
      requestOtp: requestOtp({'requiresOtp': true}),
      fetchPin: fetchPin('remote-pin'),
    );

    expect(step.isOffline, isFalse);
    expect(step.reply, {'requiresOtp': true});
    // fetchPin is started (not awaited) beside the code request.
    expect(calls, ['localPin', 'fetchPin', 'requestOtp']);
    expect(await step.pinRecord, 'remote-pin');
  });

  test('new device: the PIN lookup is not awaited before the code request',
      () async {
    final lookup = Completer<String?>();
    var requested = false;

    final pending = requestPinOtp<String>(
      localPin: () async => null,
      shouldForceOffline: (_) async => false,
      requestOtp: () async {
        requested = true;
        return {'requiresOtp': true};
      },
      fetchPin: () => lookup.future,
    );

    final step = await pending;
    expect(requested, isTrue, reason: 'the lookup is still pending');
    lookup.complete('remote-pin');
    expect(await step.pinRecord, 'remote-pin');
  });

  test('speed budget: only the code request is waited on', () async {
    // The probe and the PIN lookup never answer. If either were awaited
    // before the code request, this would hang and time out.
    final never = Completer<Never>();

    final step = await requestPinOtp<String>(
      localPin: () async => null,
      shouldForceOffline: (_) => never.future,
      requestOtp: () async => {'requiresOtp': true},
      fetchPin: () => never.future,
    ).timeout(const Duration(seconds: 2));

    expect(step.reply, {'requiresOtp': true});
  });

  test('cached PIN + offline: signs in offline, never asks for a code',
      () async {
    final step = await requestPinOtp<String>(
      localPin: localPin('cached'),
      shouldForceOffline: probe(offline: true),
      requestOtp: requestOtp({'requiresOtp': true}),
      fetchPin: fetchPin('remote'),
    );

    expect(step.isOffline, isTrue);
    expect(step.offlinePin, 'cached');
    expect(calls, isNot(contains('requestOtp')));
    expect(calls, isNot(contains('fetchPin')));
  });

  test('cached PIN + online: still asks for a code (MFA not skipped)',
      () async {
    final step = await requestPinOtp<String>(
      localPin: localPin('cached'),
      shouldForceOffline: probe(offline: false),
      requestOtp: requestOtp({'requiresOtp': true}),
      fetchPin: fetchPin('remote'),
    );

    expect(step.isOffline, isFalse);
    expect(calls, contains('requestOtp'));
    expect(calls, isNot(contains('fetchPin')), reason: 'cache is the record');
    expect(await step.pinRecord, 'cached');
  });

  test('no code needed: the PIN record is there to sign in with', () async {
    final step = await requestPinOtp<String>(
      localPin: localPin(null),
      shouldForceOffline: probe(offline: false),
      requestOtp: requestOtp({'requiresOtp': false}),
      fetchPin: fetchPin('remote-pin'),
    );

    expect(step.reply?['requiresOtp'], isFalse);
    expect(await step.pinRecord, 'remote-pin');
  });

  test('unknown PIN: the lookup error wins, as before the reorder', () async {
    final unknownPin = StateError('needs signup');

    await expectLater(
      requestPinOtp<String>(
        localPin: () async => null,
        shouldForceOffline: (_) async => false,
        requestOtp: () async => throw Exception('HTTP 404'),
        fetchPin: () async => throw unknownPin,
      ),
      throwsA(same(unknownPin)),
    );
  });

  test('code request fails but the PIN exists: that failure is reported',
      () async {
    await expectLater(
      requestPinOtp<String>(
        localPin: () async => null,
        shouldForceOffline: (_) async => false,
        requestOtp: () async => throw TimeoutException('slow server'),
        fetchPin: () async => 'remote-pin',
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a stalled code request gives up after its timeout', () async {
    final never = Completer<Map<String, dynamic>>();

    await expectLater(
      requestPinOtp<String>(
        localPin: () async => null,
        shouldForceOffline: (_) async => false,
        requestOtp: () => never.future,
        fetchPin: () async => 'remote-pin',
        requestTimeout: const Duration(milliseconds: 50),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('the code request is bounded at 20 s by default', () async {
    final timers = <Duration>[];
    await runZoned(
      () => requestPinOtp<String>(
        localPin: () async => null,
        shouldForceOffline: (_) async => false,
        // Still pending when the timeout is attached, so it arms a timer.
        requestOtp: () {
          final reply = Completer<Map<String, dynamic>>();
          scheduleMicrotask(() => reply.complete({'requiresOtp': true}));
          return reply.future;
        },
        fetchPin: () async => 'remote-pin',
      ),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          timers.add(duration);
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    expect(timers, contains(const Duration(seconds: 20)));
  });

  test('a failed lookup nobody reads is not an unhandled error', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final step = await requestPinOtp<String>(
        localPin: () async => null,
        shouldForceOffline: (_) async => false,
        requestOtp: () async => {'requiresOtp': true},
        fetchPin: () async => throw StateError('lookup failed'),
      );
      expect(step.reply, isNotNull);
      await Future<void>.delayed(Duration.zero);
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('a local read failure counts as nothing cached', () async {
    final step = await requestPinOtp<String>(
      localPin: () async => throw StateError('db locked'),
      shouldForceOffline: probe(offline: true),
      requestOtp: requestOtp({'requiresOtp': true}),
      fetchPin: fetchPin('remote-pin'),
    );
    expect(step.isOffline, isFalse);
    expect(calls, isNot(contains('probe')));
  });
}
