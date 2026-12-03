import 'dart:convert';
import 'dart:typed_data';

import 'package:flipper_dashboard/features/transfer_handover/handover_nfc.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _bytes(List<int> b) => Uint8List.fromList(b);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('APDUs', () {
    test('SELECT names the handover AID and asks for data back', () {
      expect(handoverSelectApdu(), [
        0x00, 0xA4, 0x04, 0x00, 0x09, //
        0xF0, 0x46, 0x4C, 0x49, 0x50, 0x50, 0x45, 0x52, 0x01, //
        0x00,
      ]);
      // "FLIPPER" after the proprietary F0, then version 01.
      expect(ascii.decode(handoverSelectApdu().sublist(6, 13)), 'FLIPPER');
      expect(handoverGetDataApdu, [0x80, 0xCA, 0x00, 0x00, 0x00]);
    });

    test('a 90 00 response carries the payload', () {
      const payload = 'flipper-handover:v1:req-1:driver-1:123456';
      expect(
        handoverPayloadFromResponse(
          _bytes([...utf8.encode(payload), 0x90, 0x00]),
        ),
        payload,
      );
      expect(
        handoverPayloadFromData(_bytes(utf8.encode(' $payload\n')), 0x90, 0),
        payload,
      );
    });

    test('an answer says what the tap was', () {
      final payload = _bytes([...'flipper-handover:v1:x'.codeUnits]);
      expect(
        handoverNfcAnswer(payload, 0x90, 0x00),
        isA<HandoverNfcRead>().having(
          (e) => e.payload,
          'payload',
          'flipper-handover:v1:x',
        ),
      );
      // Selected, but empty: ask again with GET DATA.
      expect(handoverNfcAnswer(_bytes([]), 0x90, 0x00), isNull);
      // The driver's Hand over is closed or its code ran out.
      expect(
        handoverNfcAnswerFromResponse(_bytes([0x69, 0x85])),
        isA<HandoverNfcNotReady>(),
      );
      // Another card's AID, an odd status, a short answer: not ours.
      expect(
        handoverNfcAnswerFromResponse(_bytes([0x6A, 0x82])),
        isA<HandoverNfcIgnored>(),
      );
      expect(
        handoverNfcAnswerFromResponse(_bytes([0x6D, 0x00])),
        isA<HandoverNfcIgnored>(),
      );
      expect(
        handoverNfcAnswerFromResponse(_bytes([0x90])),
        isA<HandoverNfcIgnored>(),
      );
    });

    test('anything else reads as nothing', () {
      // Not ready (the driver's screen is closed or the code ran out).
      expect(handoverPayloadFromResponse(_bytes([0x69, 0x85])), isNull);
      expect(handoverPayloadFromResponse(_bytes([0x41, 0x69, 0x85])), isNull);
      // Another card's AID.
      expect(handoverPayloadFromResponse(_bytes([0x41, 0x6A, 0x82])), isNull);
      // No data, blank data, not text.
      expect(handoverPayloadFromData(_bytes([]), 0x90, 0x00), isNull);
      expect(handoverPayloadFromData(_bytes([0x20]), 0x90, 0x00), isNull);
      expect(handoverPayloadFromData(_bytes([0xFF, 0xFE]), 0x90, 0x00), isNull);
    });
  });

  group('MethodChannelHandoverNfcCard', () {
    const channel = MethodChannel('rw.flipper/handover_hce');
    late List<MethodCall> calls;
    late Object? Function(MethodCall call) answer;

    setUp(() {
      calls = [];
      answer = (_) => null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return answer(call);
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('on Android it asks the app and hands it the payload', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final card = MethodChannelHandoverNfcCard();
      answer = (call) => call.method == 'ready' ? true : null;

      expect(await card.ready(), isTrue);
      final until = DateTime.utc(2026, 12, 3, 10, 0, 30);
      expect(await card.show('payload', until), isTrue);
      await card.clear();

      expect(calls.map((c) => c.method), ['ready', 'show', 'clear']);
      expect(calls[1].arguments, {
        'payload': 'payload',
        'validUntil': until.millisecondsSinceEpoch,
      });
    });

    test('a failing channel means no tap, never an error', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final card = MethodChannelHandoverNfcCard();
      answer = (_) => throw PlatformException(code: 'nfc');

      expect(await card.ready(), isFalse);
      // Not taken, so the screen hands it over again.
      expect(await card.show('payload', DateTime.now()), isFalse);
      await card.clear();
      expect(calls, hasLength(3));
    });

    test('a missing plugin means no tap', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final card = MethodChannelHandoverNfcCard(
        channel: const MethodChannel('rw.flipper/handover_hce_missing'),
      );
      expect(await card.ready(), isFalse);
      await card.show('payload', DateTime.now());
      await card.clear();
    });

    test('other platforms never call the app', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final card = MethodChannelHandoverNfcCard();
      expect(await card.ready(), isFalse);
      await card.show('payload', DateTime.now());
      await card.clear();
      expect(calls, isEmpty);
    });
  });

  group('PluginHandoverNfcReader', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('off on desktop and, without the build flag, on iPhone', () async {
      final reader = PluginHandoverNfcReader();
      for (final platform in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.iOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(await reader.mode(), HandoverNfcMode.off, reason: '$platform');
      }
    });

    test('off when NFC cannot be checked', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await PluginHandoverNfcReader().mode(), HandoverNfcMode.off);
    });

    test('stopping a reader that never started is a no-op', () async {
      await PluginHandoverNfcReader().stop(iosError: 'x');
    });
  });
}
