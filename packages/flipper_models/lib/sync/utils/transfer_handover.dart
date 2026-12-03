import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flipper_models/db_model_export.dart';

/// Driver handover for a branch transfer.
///
/// At dispatch the sender stores a random [InventoryRequest.handoverSecret] on
/// the transfer. The driver's phone shows a rotating 6-digit code derived from
/// it (TOTP, RFC 6238 with HMAC-SHA256, 30 s steps), as a QR payload and as
/// digits. The receiver's phone derives the same code from its own copy of the
/// transfer, so both sides work with no network.
///
/// What it proves: the driver's phone was at the handover, or its code was
/// relayed soon after: [verifyHandover] also accepts the [handoverSkewSteps]
/// steps either side, so a relayed code passes for up to about 90 s. It cannot
/// stop a receiver who controls their own app; it is a delivery record, not a
/// fraud control.

/// How long one code is shown.
const Duration handoverStep = Duration(seconds: 30);

/// Payload prefix: `flipper-handover:v1:<requestId>:<driverUserId>:<code>`.
const String handoverPayloadPrefix = 'flipper-handover:v1:';

/// A fresh per-transfer secret: 20 random bytes, base64url without padding.
String newHandoverSecret({Random? random}) {
  final rng = random ?? Random.secure();
  final bytes = Uint8List.fromList(
    List<int>.generate(20, (_) => rng.nextInt(256)),
  );
  return base64Url.encode(bytes).replaceAll('=', '');
}

Uint8List _secretBytes(String secret) {
  final padded = secret.padRight((secret.length + 3) ~/ 4 * 4, '=');
  return Uint8List.fromList(base64Url.decode(padded));
}

int _stepOf(DateTime at) =>
    at.millisecondsSinceEpoch ~/ handoverStep.inMilliseconds;

/// The 6-digit code for [secret] during the step containing [at].
String handoverCode(String secret, DateTime at) =>
    _codeForStep(secret, _stepOf(at));

String _codeForStep(String secret, int step) {
  final counter = ByteData(8)..setInt64(0, step);
  final digest = Hmac(
    sha256,
    _secretBytes(secret),
  ).convert(counter.buffer.asUint8List()).bytes;
  final offset = digest.last & 0x0f;
  final binary =
      ((digest[offset] & 0x7f) << 24) |
      ((digest[offset + 1] & 0xff) << 16) |
      ((digest[offset + 2] & 0xff) << 8) |
      (digest[offset + 3] & 0xff);
  return (binary % 1000000).toString().padLeft(6, '0');
}

/// Seconds until the code shown at [at] changes.
int handoverSecondsLeft(DateTime at) {
  final stepMs = handoverStep.inMilliseconds;
  final into = at.millisecondsSinceEpoch % stepMs;
  return ((stepMs - into) / 1000).ceil();
}

/// The QR / NFC payload the driver's phone shows at [at], or null when the
/// transfer has no driver or secret.
String? handoverPayload(InventoryRequest request, DateTime at) {
  final secret = request.handoverSecret;
  final driver = request.driverUserId;
  if (secret == null || secret.isEmpty || driver == null || driver.isEmpty) {
    return null;
  }
  return '$handoverPayloadPrefix${request.id}:$driver:'
      '${handoverCode(secret, at)}';
}

/// Outcome of checking a scanned payload or typed code.
enum HandoverCheck {
  ok,

  /// A valid-looking code for another transfer.
  wrongTransfer,

  /// The code was made by someone other than the assigned driver.
  wrongDriver,

  /// The right transfer, but the code is no longer current.
  expired,

  /// Not a handover code at all, or the transfer has no driver.
  invalid,
}

/// Steps of clock difference accepted either way: phones' clocks drift, and a
/// receiver's clock a minute off must still accept a fresh code.
const int handoverSkewSteps = 2;

/// Checks [input] (a full payload, or just the 6 digits) against [request] at
/// [now]. Up to [handoverSkewSteps] steps of clock skew either way are
/// accepted.
HandoverCheck verifyHandover(
  InventoryRequest request,
  String input,
  DateTime now,
) {
  final secret = request.handoverSecret;
  final driver = request.driverUserId;
  if (secret == null || secret.isEmpty || driver == null || driver.isEmpty) {
    return HandoverCheck.invalid;
  }

  final raw = input.trim();
  String code;
  if (raw.startsWith(handoverPayloadPrefix)) {
    final parts = raw.substring(handoverPayloadPrefix.length).split(':');
    if (parts.length != 3) return HandoverCheck.invalid;
    final (requestId, driverId, payloadCode) = (parts[0], parts[1], parts[2]);
    if (requestId != request.id) return HandoverCheck.wrongTransfer;
    if (driverId != driver) return HandoverCheck.wrongDriver;
    code = payloadCode;
  } else {
    code = raw.replaceAll(RegExp(r'\s'), '');
  }
  if (!RegExp(r'^\d{6}$').hasMatch(code)) return HandoverCheck.invalid;

  final step = _stepOf(now);
  for (var d = -handoverSkewSteps; d <= handoverSkewSteps; d++) {
    if (_constantTimeEquals(_codeForStep(secret, step + d), code)) {
      return HandoverCheck.ok;
    }
  }
  return HandoverCheck.expired;
}

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// How the receiver proved the handover.
abstract final class HandoverMethod {
  static const String qr = 'qr';
  static const String code = 'code';
  static const String nfc = 'nfc';
  static const String override = 'override';
}

/// What the receiver brings to [receiveTransfer] when a driver is assigned.
class TransferHandoverProof {
  const TransferHandoverProof._({
    required this.method,
    this.driverUserId,
    this.code,
    this.checkedAt,
    this.overrideBy,
    this.overrideReason,
  });

  /// The driver's [code] checked out at [checkedAt] ([verifyHandover] ok).
  /// Both are kept so [receiveTransfer] checks the code again itself.
  const TransferHandoverProof.verified({
    required String method,
    required String driverUserId,
    required String code,
    required DateTime checkedAt,
  }) : this._(
         method: method,
         driverUserId: driverUserId,
         code: code,
         checkedAt: checkedAt,
       );

  /// A manager skipped the handover (phone dead or lost).
  const TransferHandoverProof.override({
    required String byUserId,
    required String reason,
  }) : this._(
         method: HandoverMethod.override,
         overrideBy: byUserId,
         overrideReason: reason,
       );

  final String method;
  final String? driverUserId;

  /// What the receiver scanned or typed.
  final String? code;
  final DateTime? checkedAt;
  final String? overrideBy;
  final String? overrideReason;

  bool get isOverride => method == HandoverMethod.override;

  /// The receiver-owned fields this proof writes.
  Map<String, dynamic> toFields(DateTime at) => {
    'handoverAt': at.toIso8601String(),
    'handoverMethod': method,
    if (driverUserId != null) 'handedOverBy': driverUserId,
    if (overrideBy != null) 'handoverOverrideBy': overrideBy,
    if (overrideReason != null) 'handoverOverrideReason': overrideReason,
  };
}

/// Receive was attempted on a transfer with a driver but no handover.
class HandoverRequiredException implements Exception {
  const HandoverRequiredException(this.requestId);

  final String requestId;

  @override
  String toString() => 'Transfer $requestId needs the driver handover first';
}

/// How long after the scan the count may be confirmed with that proof.
const Duration handoverProofLifetime = Duration(minutes: 30);

/// [at] happened under the current driver assignment: not before
/// [InventoryRequest.driverAssignedAt]. With no assignment time, any recorded
/// moment counts.
bool _sinceAssignment(InventoryRequest request, DateTime? at) {
  if (at == null) return false;
  final assigned = request.driverAssignedAt;
  return assigned == null || !at.isBefore(assigned);
}

/// The current assignment was handed over. A handover from an earlier
/// dispatch (before [InventoryRequest.driverAssignedAt]) does not count: one
/// driver's handover never completes another assignment.
bool transferHandedOver(InventoryRequest request) =>
    _sinceAssignment(request, request.handoverAt);

/// When the current driver picked the goods up, or null. An earlier driver's
/// pickup belongs to that dispatch: the new driver records their own.
DateTime? currentPickupAt(InventoryRequest request) =>
    _sinceAssignment(request, request.pickedUpAt) ? request.pickedUpAt : null;

/// A driver is assigned and has not handed over since that assignment. A
/// later dispatch with a driver needs its own handover, even if an earlier
/// one happened.
bool transferNeedsHandover(InventoryRequest request) {
  final driver = request.driverUserId;
  if (driver == null || driver.isEmpty) return false;
  return !transferHandedOver(request);
}

/// Whether [proof] lets the receive go on: a manager's skip (recorded with
/// who and why), or the assigned driver's code, checked here again at the
/// time it was scanned, scanned within [handoverProofLifetime].
bool handoverProofHolds(
  InventoryRequest request,
  TransferHandoverProof? proof, {
  DateTime? now,
}) {
  if (proof == null) return false;
  if (proof.isOverride) {
    return (proof.overrideBy ?? '').isNotEmpty &&
        (proof.overrideReason ?? '').isNotEmpty;
  }
  final code = proof.code;
  final at = proof.checkedAt;
  if (code == null || at == null) return false;
  if (proof.driverUserId != request.driverUserId) return false;
  final age = (now ?? DateTime.now()).difference(at);
  if (age.isNegative || age > handoverProofLifetime) return false;
  return verifyHandover(request, code, at) == HandoverCheck.ok;
}

/// Wrong codes allowed in a row on one transfer before a pause.
const int handoverMaxWrongCodes = 5;

/// The pause after [handoverMaxWrongCodes] wrong codes.
const Duration handoverLockout = Duration(seconds: 60);

/// Counts wrong codes per transfer on this device and pauses checking after
/// too many in a row, so 6 digits cannot be guessed by trying them all.
class HandoverAttempts {
  HandoverAttempts({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, int> _wrong = {};
  final Map<String, DateTime> _lockedUntil = {};

  /// Seconds left in a pause for [requestId], or 0 when codes may be tried.
  int lockedFor(String requestId) {
    final until = _lockedUntil[requestId];
    if (until == null) return 0;
    final left = until.difference(_clock()).inSeconds;
    if (left <= 0) {
      _lockedUntil.remove(requestId);
      return 0;
    }
    return left + 1;
  }

  void wrong(String requestId) {
    final n = (_wrong[requestId] ?? 0) + 1;
    if (n >= handoverMaxWrongCodes) {
      _wrong.remove(requestId);
      _lockedUntil[requestId] = _clock().add(handoverLockout);
    } else {
      _wrong[requestId] = n;
    }
  }

  void accepted(String requestId) {
    _wrong.remove(requestId);
    _lockedUntil.remove(requestId);
  }

  /// One counter for the whole app: the scan and the typed code share it.
  static final HandoverAttempts shared = HandoverAttempts();
}

/// Where a delivery is, from the driver's side.
enum DeliveryStage { readyToPickUp, onTheWay, delivered }

/// The stage of the current assignment: a handover, receipt or pickup from
/// an earlier dispatch (before [InventoryRequest.driverAssignedAt]) belongs
/// to that dispatch, so a reassigned transfer starts over for its new driver.
DeliveryStage deliveryStage(InventoryRequest request) {
  if (transferHandedOver(request) ||
      request.status == 'fulfilled' ||
      _sinceAssignment(request, request.receivedAt)) {
    return DeliveryStage.delivered;
  }
  if (currentPickupAt(request) != null) return DeliveryStage.onTheWay;
  return DeliveryStage.readyToPickUp;
}
