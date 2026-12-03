import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/nfc_manager_android.dart';
import 'package:nfc_manager/nfc_manager_ios.dart';

/// Phone-to-phone handover by tap.
///
/// The driver's Android phone acts as a contactless card (host card
/// emulation, `HandoverHceService` in the app) that answers one private AID
/// with the same `flipper-handover:v1:…` payload the QR shows. The receiving
/// phone reads it like a card and runs the same `verifyHandover`, so a tap
/// proves exactly what a scan does.
///
/// iPhones cannot act as a card, so an iPhone driver shows the QR only. An
/// iPhone can read an Android driver's phone once the app has Apple's NFC
/// tag reading capability; until then [kHandoverNfcIos] keeps it off.

/// The private application id the driver's phone answers (`F0` = proprietary,
/// then "FLIPPER" in ASCII and a version byte). Must match
/// `res/xml/handover_apdu_service.xml` and the iOS Info.plist list.
const String handoverAid = 'F0464C495050455201';

/// iPhone receivers read the tap only when the build has Apple's NFC tag
/// reading entitlement (`--dart-define=HANDOVER_NFC_IOS=true`).
const bool kHandoverNfcIos = bool.fromEnvironment('HANDOVER_NFC_IOS');

Uint8List _hex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// ISO 7816 SELECT by AID for [handoverAid], expecting data back.
Uint8List handoverSelectApdu() {
  final aid = _hex(handoverAid);
  return Uint8List.fromList([0x00, 0xA4, 0x04, 0x00, aid.length, ...aid, 0x00]);
}

/// GET DATA: asks for the payload again (used when SELECT returned none).
final Uint8List handoverGetDataApdu = Uint8List.fromList([
  0x80,
  0xCA,
  0x00,
  0x00,
  0x00,
]);

/// The payload in a card response, or null unless it ends in `90 00` and
/// carries text.
String? handoverPayloadFromResponse(Uint8List response) {
  if (response.length < 3) return null;
  final sw1 = response[response.length - 2];
  final sw2 = response[response.length - 1];
  return handoverPayloadFromData(
    Uint8List.sublistView(response, 0, response.length - 2),
    sw1,
    sw2,
  );
}

/// Same as [handoverPayloadFromResponse] with the status words apart (iOS).
String? handoverPayloadFromData(Uint8List data, int sw1, int sw2) {
  if (sw1 != 0x90 || sw2 != 0x00 || data.isEmpty) return null;
  try {
    final text = utf8.decode(data).trim();
    return text.isEmpty ? null : text;
  } on FormatException {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Driver: this phone is the card
// ---------------------------------------------------------------------------

/// The driver's side: hands the current payload to the app's card service.
abstract class HandoverNfcCard {
  /// True when this phone can act as a card and NFC is switched on.
  Future<bool> ready();

  /// The payload to answer with until [validUntil]; the service answers
  /// nothing after that, so a backgrounded screen never hands out a stale
  /// code. False when the card did not take it (the caller tries again).
  Future<bool> show(String payload, DateTime validUntil);

  /// Stop answering.
  Future<void> clear();
}

class MethodChannelHandoverNfcCard implements HandoverNfcCard {
  MethodChannelHandoverNfcCard({@visibleForTesting MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('rw.flipper/handover_hce');

  final MethodChannel _channel;

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> ready() async {
    if (!_android) return false;
    try {
      return await _channel.invokeMethod<bool>('ready') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> show(String payload, DateTime validUntil) async {
    if (!_android) return false;
    try {
      await _channel.invokeMethod<void>('show', {
        'payload': payload,
        'validUntil': validUntil.millisecondsSinceEpoch,
      });
      return true;
    } on PlatformException {
      // Tap is a convenience; the QR still works.
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('clear');
    } on PlatformException {
      // Nothing to clear.
    } on MissingPluginException {
      // Same.
    }
  }
}

// ---------------------------------------------------------------------------
// Receiver: this phone reads the driver's
// ---------------------------------------------------------------------------

/// What a reader session reports.
sealed class HandoverNfcEvent {
  const HandoverNfcEvent();
}

/// A phone came into range; reading it now.
class HandoverNfcTouched extends HandoverNfcEvent {
  const HandoverNfcTouched();
}

/// The driver's payload, to verify like a scanned QR.
class HandoverNfcRead extends HandoverNfcEvent {
  const HandoverNfcRead(this.payload);
  final String payload;
}

/// The phones parted mid-read: holding them together longer fixes it.
class HandoverNfcFailed extends HandoverNfcEvent {
  const HandoverNfcFailed();
}

/// The driver's phone answered but has no current code (`69 85`): its Hand
/// over screen is closed or was in the background too long. Holding on
/// longer will not help; reopening Hand over will.
class HandoverNfcNotReady extends HandoverNfcEvent {
  const HandoverNfcNotReady();
}

/// Not a handover phone (a bank or transit card, another app's card, a tag
/// that is not ISO-DEP). Nothing to tell the receiver.
class HandoverNfcIgnored extends HandoverNfcEvent {
  const HandoverNfcIgnored();
}

/// What one answer from the other phone means: a payload, a driver phone
/// with no current code, or not ours. Null when our AID was selected but
/// came back empty, so the reader asks again with GET DATA.
HandoverNfcEvent? handoverNfcAnswer(Uint8List data, int sw1, int sw2) {
  if (sw1 == 0x90 && sw2 == 0x00) {
    final payload = handoverPayloadFromData(data, sw1, sw2);
    return payload == null ? null : HandoverNfcRead(payload);
  }
  if (sw1 == 0x69 && sw2 == 0x85) return const HandoverNfcNotReady();
  return const HandoverNfcIgnored();
}

/// [handoverNfcAnswer] for a whole response (status words at the end).
HandoverNfcEvent? handoverNfcAnswerFromResponse(Uint8List response) {
  if (response.length < 2) return const HandoverNfcIgnored();
  return handoverNfcAnswer(
    Uint8List.sublistView(response, 0, response.length - 2),
    response[response.length - 2],
    response[response.length - 1],
  );
}

/// How the receiver starts a read.
enum HandoverNfcMode {
  /// No tap on this phone.
  off,

  /// Always listening while the step is open (Android reader mode, silent).
  background,

  /// The receiver taps a button first (iOS shows its own reading sheet).
  onDemand,
}

abstract class HandoverNfcReader {
  Future<HandoverNfcMode> mode();

  /// Starts reading; events arrive on [onEvent] until [stop].
  Future<void> start({
    required void Function(HandoverNfcEvent event) onEvent,
    String? iosAlert,
  });

  Future<void> stop({String? iosError});
}

class PluginHandoverNfcReader implements HandoverNfcReader {
  bool _running = false;

  @override
  Future<HandoverNfcMode> mode() async {
    if (kIsWeb) return HandoverNfcMode.off;
    final platform = defaultTargetPlatform;
    if (platform != TargetPlatform.android &&
        !(platform == TargetPlatform.iOS && kHandoverNfcIos)) {
      return HandoverNfcMode.off;
    }
    try {
      final availability = await NfcManager.instance.checkAvailability();
      if (availability != NfcAvailability.enabled) return HandoverNfcMode.off;
    } catch (_) {
      return HandoverNfcMode.off;
    }
    return platform == TargetPlatform.android
        ? HandoverNfcMode.background
        : HandoverNfcMode.onDemand;
  }

  @override
  Future<void> start({
    required void Function(HandoverNfcEvent event) onEvent,
    String? iosAlert,
  }) async {
    if (_running) return;
    _running = true;
    try {
      await NfcManager.instance.startSession(
        pollingOptions: const {NfcPollingOption.iso14443},
        alertMessageIos: iosAlert,
        noPlatformSoundsAndroid: true,
        onSessionErrorIos: (_) => _running = false,
        onDiscovered: (tag) async {
          onEvent(const HandoverNfcTouched());
          final outcome = await _read(tag);
          onEvent(outcome);
          if (defaultTargetPlatform == TargetPlatform.iOS &&
              outcome is! HandoverNfcRead) {
            await NfcManagerIos.instance.tagSessionRestartPolling();
          }
        },
      );
    } catch (_) {
      _running = false;
    }
  }

  /// SELECT, then GET DATA only if our AID was selected without data. A
  /// read that throws means the phones parted; anything that is not our
  /// card is ignored.
  Future<HandoverNfcEvent> _read(NfcTag tag) async {
    try {
      final android = IsoDepAndroid.from(tag);
      if (android != null) {
        await android.setTimeout(2000);
        return handoverNfcAnswerFromResponse(
              await android.transceive(handoverSelectApdu()),
            ) ??
            handoverNfcAnswerFromResponse(
              await android.transceive(handoverGetDataApdu),
            ) ??
            const HandoverNfcIgnored();
      }
      final ios = Iso7816Ios.from(tag);
      if (ios != null) {
        // iOS has already selected the AID listed in Info.plist; select again
        // to get its answer, then fall back to GET DATA.
        for (final apdu in [handoverSelectApdu(), handoverGetDataApdu]) {
          final r = await ios.sendCommandRaw(data: apdu);
          final outcome = handoverNfcAnswer(
            r.payload,
            r.statusWord1,
            r.statusWord2,
          );
          if (outcome != null) return outcome;
        }
        return const HandoverNfcIgnored();
      }
    } catch (_) {
      // Moved apart mid-read.
      return const HandoverNfcFailed();
    }
    return const HandoverNfcIgnored();
  }

  @override
  Future<void> stop({String? iosError}) async {
    if (!_running) return;
    _running = false;
    try {
      await NfcManager.instance.stopSession(errorMessageIos: iosError);
    } catch (_) {
      // Already stopped.
    }
  }
}

final handoverNfcCardProvider = Provider<HandoverNfcCard>(
  (ref) => MethodChannelHandoverNfcCard(),
);

final handoverNfcReaderProvider = Provider<HandoverNfcReader>(
  (ref) => PluginHandoverNfcReader(),
);
