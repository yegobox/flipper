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
  /// code.
  Future<void> show(String payload, DateTime validUntil);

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
  Future<void> show(String payload, DateTime validUntil) async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('show', {
        'payload': payload,
        'validUntil': validUntil.millisecondsSinceEpoch,
      });
    } on PlatformException {
      // Tap is a convenience; the QR still works.
    } on MissingPluginException {
      // Same.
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

/// The phones parted too soon, or the other phone is not handing over.
class HandoverNfcFailed extends HandoverNfcEvent {
  const HandoverNfcFailed();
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
          final payload = await _read(tag);
          onEvent(
            payload == null
                ? const HandoverNfcFailed()
                : HandoverNfcRead(payload),
          );
          if (defaultTargetPlatform == TargetPlatform.iOS) {
            if (payload == null) {
              await NfcManagerIos.instance.tagSessionRestartPolling();
            }
          }
        },
      );
    } catch (_) {
      _running = false;
    }
  }

  Future<String?> _read(NfcTag tag) async {
    try {
      final android = IsoDepAndroid.from(tag);
      if (android != null) {
        await android.setTimeout(2000);
        final selected = handoverPayloadFromResponse(
          await android.transceive(handoverSelectApdu()),
        );
        return selected ??
            handoverPayloadFromResponse(
              await android.transceive(handoverGetDataApdu),
            );
      }
      final ios = Iso7816Ios.from(tag);
      if (ios != null) {
        // iOS has already selected the AID listed in Info.plist; select again
        // to get its answer, then fall back to GET DATA.
        for (final apdu in [handoverSelectApdu(), handoverGetDataApdu]) {
          final r = await ios.sendCommandRaw(data: apdu);
          final payload = handoverPayloadFromData(
            r.payload,
            r.statusWord1,
            r.statusWord2,
          );
          if (payload != null) return payload;
        }
      }
    } catch (_) {
      // Moved apart mid-read, or not our card.
    }
    return null;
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
