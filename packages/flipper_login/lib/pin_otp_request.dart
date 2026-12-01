import 'dart:async';

/// What the SMS PIN step decided.
class PinOtpStep<P> {
  const PinOtpStep._({this.offlinePin, this.reply, this.pinRecord});

  /// No network, and the PIN matches one cached on this device: sign in
  /// offline, without a code (`apps/flipper/knowlege.md`, 2026-07-23).
  const PinOtpStep.offline(P pin) : this._(offlinePin: pin);

  /// The server answered the code request.
  const PinOtpStep.requested({
    required Map<String, dynamic> reply,
    required Future<P?> pinRecord,
  }) : this._(reply: reply, pinRecord: pinRecord);

  final P? offlinePin;
  final Map<String, dynamic>? reply;

  /// The PIN record, looked up alongside the code request. Already resolved by
  /// the time the user has typed the code, so submitting it costs no second
  /// lookup. Completes with the lookup's own error when it failed.
  final Future<P?>? pinRecord;

  bool get isOffline => offlinePin != null;
}

/// The SMS PIN step: ask for the code first, with nothing on the network in
/// front of it.
///
/// Sign-in used to be fast because the PIN step only called `requestOtp`.
/// Since 2026-07 a server PIN lookup and a connectivity probe ran first, and
/// on a new device (nothing cached) the user waited for all three before the
/// code field appeared. Now:
///
/// 1. [localPin] looks only on this device (no network).
/// 2. Only when that finds the PIN is connectivity checked, so a cached PIN
///    still signs in offline ([shouldForceOffline]).
/// 3. Otherwise [requestOtp] goes out at once, and [fetchPin] runs beside it
///    instead of before it.
///
/// The code request gets [requestTimeout] (20 s, like the PIN lookup it used
/// to follow). Without it a stalled network waited out the HTTP client's 60 s.
///
/// If the code request fails and the PIN lookup failed too, the lookup's
/// error is thrown (an unknown PIN is `NeedSignUpException`), so the user sees
/// the same message as before this reordering.
Future<PinOtpStep<P>> requestPinOtp<P>({
  required Future<P?> Function() localPin,
  required Future<bool> Function(P pin) shouldForceOffline,
  required Future<Map<String, dynamic>> Function() requestOtp,
  required Future<P?> Function() fetchPin,
  Duration requestTimeout = const Duration(seconds: 20),
}) async {
  P? local;
  try {
    local = await localPin();
  } catch (_) {
    // A local read failure is the same as nothing cached.
  }
  if (local != null && await shouldForceOffline(local)) {
    return PinOtpStep.offline(local);
  }

  final Future<P?> pinRecord = local != null ? Future.value(local) : fetchPin();
  // Read later (code submit), possibly never: keep a failure from surfacing as
  // an unhandled error while the user types the code.
  pinRecord.ignore();

  final Map<String, dynamic> reply;
  try {
    reply = await requestOtp().timeout(
      requestTimeout,
      onTimeout: () => throw TimeoutException(
        'The Flipper server took too long to send the code.',
        requestTimeout,
      ),
    );
  } catch (_) {
    await pinRecord;
    rethrow;
  }
  return PinOtpStep.requested(reply: reply, pinRecord: pinRecord);
}
