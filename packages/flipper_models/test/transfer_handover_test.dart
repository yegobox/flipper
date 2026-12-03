import 'dart:math';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flutter_test/flutter_test.dart';

InventoryRequest _request({
  String id = 'req-1',
  String? driver = 'driver-1',
  String? secret,
  DateTime? handoverAt,
  DateTime? pickedUpAt,
  String? status,
  DateTime? receivedAt,
}) => InventoryRequest(
  id: id,
  branchId: 'B',
  status: status,
  driverUserId: driver,
  driverName: 'Jean Ndayishimiye',
  handoverSecret: secret ?? newHandoverSecret(random: Random(7)),
  handoverAt: handoverAt,
  pickedUpAt: pickedUpAt,
  receivedAt: receivedAt,
);

void main() {
  final t0 = DateTime.utc(2026, 12, 2, 10, 0, 5);

  group('codes', () {
    test('6 digits, stable within a step, new in the next', () {
      final secret = newHandoverSecret(random: Random(1));
      final a = handoverCode(secret, t0);
      expect(a, matches(RegExp(r'^\d{6}$')));
      expect(handoverCode(secret, t0.add(const Duration(seconds: 20))), a);
      expect(
        handoverCode(secret, t0.add(const Duration(seconds: 30))),
        isNot(a),
      );
    });

    test('different secrets give different codes', () {
      final a = handoverCode(newHandoverSecret(random: Random(1)), t0);
      final b = handoverCode(newHandoverSecret(random: Random(2)), t0);
      expect(a, isNot(b));
    });

    test('a secret is 20 random bytes as base64url, no padding', () {
      final s = newHandoverSecret();
      expect(s, isNot(contains('=')));
      expect(s.length, 27);
    });

    test('seconds left counts down to the next step', () {
      expect(handoverSecondsLeft(DateTime.utc(2026, 12, 2, 10, 0, 0)), 30);
      expect(handoverSecondsLeft(DateTime.utc(2026, 12, 2, 10, 0, 29)), 1);
    });
  });

  group('payload', () {
    test('carries transfer, driver and the current code', () {
      final r = _request();
      final p = handoverPayload(r, t0)!;
      expect(
        p,
        '${handoverPayloadPrefix}req-1:driver-1:'
        '${handoverCode(r.handoverSecret!, t0)}',
      );
    });

    test('none without a driver or secret', () {
      expect(handoverPayload(_request(driver: null), t0), isNull);
      expect(handoverPayload(_request(secret: ''), t0), isNull);
    });
  });

  group('verifyHandover', () {
    test('the driver\'s QR checks out', () {
      final r = _request();
      expect(verifyHandover(r, handoverPayload(r, t0)!, t0), HandoverCheck.ok);
    });

    test('typed digits check out, spaces allowed', () {
      final r = _request();
      final code = handoverCode(r.handoverSecret!, t0);
      expect(verifyHandover(r, code, t0), HandoverCheck.ok);
      expect(
        verifyHandover(r, '${code.substring(0, 3)} ${code.substring(3)}', t0),
        HandoverCheck.ok,
      );
    });

    test('two steps of clock skew either way are fine, three are not', () {
      final r = _request();
      final code = handoverCode(r.handoverSecret!, t0);
      for (final s in [-60, -30, 30, 60]) {
        expect(
          verifyHandover(r, code, t0.add(Duration(seconds: s))),
          HandoverCheck.ok,
          reason: '$s s',
        );
      }
      for (final s in [-90, 90]) {
        expect(
          verifyHandover(r, code, t0.add(Duration(seconds: s))),
          HandoverCheck.expired,
          reason: '$s s',
        );
      }
    });

    test('another transfer\'s QR', () {
      final mine = _request();
      final other = _request(id: 'req-2', secret: mine.handoverSecret);
      expect(
        verifyHandover(mine, handoverPayload(other, t0)!, t0),
        HandoverCheck.wrongTransfer,
      );
    });

    test('a QR from someone other than the assigned driver', () {
      final r = _request();
      final forged = handoverPayload(
        r,
        t0,
      )!.replaceFirst('driver-1', 'driver-2');
      expect(verifyHandover(r, forged, t0), HandoverCheck.wrongDriver);
    });

    test('junk, short codes and a transfer with no driver', () {
      final r = _request();
      expect(verifyHandover(r, 'hello', t0), HandoverCheck.invalid);
      expect(verifyHandover(r, '12345', t0), HandoverCheck.invalid);
      expect(
        verifyHandover(r, '${handoverPayloadPrefix}req-1:driver-1', t0),
        HandoverCheck.invalid,
      );
      expect(
        verifyHandover(_request(driver: null), '123456', t0),
        HandoverCheck.invalid,
      );
    });
  });

  group('proof and stages', () {
    test('a verified proof writes the receiver\'s handover fields', () {
      final at = DateTime.utc(2026, 12, 2, 10);
      final proof = TransferHandoverProof.verified(
        method: HandoverMethod.qr,
        driverUserId: 'driver-1',
        code: '123456',
        checkedAt: at,
      );
      expect(proof.isOverride, isFalse);
      expect(proof.toFields(at), {
        'handoverAt': at.toIso8601String(),
        'handoverMethod': 'qr',
        'handedOverBy': 'driver-1',
      });
    });

    test('an override records who and why', () {
      const proof = TransferHandoverProof.override(
        byUserId: 'mgr',
        reason: 'Phone is dead',
      );
      final fields = proof.toFields(DateTime.utc(2026));
      expect(proof.isOverride, isTrue);
      expect(fields['handoverMethod'], 'override');
      expect(fields['handoverOverrideBy'], 'mgr');
      expect(fields['handoverOverrideReason'], 'Phone is dead');
      expect(fields.containsKey('handedOverBy'), isFalse);
    });

    test('a handover is needed only with a driver and none done yet', () {
      expect(transferNeedsHandover(_request()), isTrue);
      expect(transferNeedsHandover(_request(driver: null)), isFalse);
      expect(transferNeedsHandover(_request(handoverAt: t0)), isFalse);
      expect(const HandoverRequiredException('r1').toString(), contains('r1'));
    });

    test('a later dispatch with a driver needs its own handover', () {
      final r = _request(handoverAt: t0)
        ..driverAssignedAt = t0.add(const Duration(hours: 1));
      expect(transferNeedsHandover(r), isTrue);
      r.driverAssignedAt = t0.subtract(const Duration(hours: 1));
      expect(transferNeedsHandover(r), isFalse);
    });

    test('the receive logic checks the proof again itself', () {
      final r = _request();
      final code = handoverCode(r.handoverSecret!, t0);
      TransferHandoverProof proof(String c, {String driver = 'driver-1'}) =>
          TransferHandoverProof.verified(
            method: HandoverMethod.code,
            driverUserId: driver,
            code: c,
            checkedAt: t0,
          );
      final soon = t0.add(const Duration(minutes: 5));

      expect(handoverProofHolds(r, proof(code), now: soon), isTrue);
      expect(handoverProofHolds(r, null, now: soon), isFalse);
      expect(handoverProofHolds(r, proof('000000'), now: soon), isFalse);
      expect(
        handoverProofHolds(r, proof(code, driver: 'driver-2'), now: soon),
        isFalse,
      );
      expect(
        handoverProofHolds(
          r,
          proof(code),
          now: t0.add(handoverProofLifetime + const Duration(minutes: 1)),
        ),
        isFalse,
        reason: 'scanned too long ago',
      );
      expect(
        handoverProofHolds(
          r,
          const TransferHandoverProof.override(byUserId: 'mgr', reason: 'x'),
        ),
        isTrue,
      );
      expect(
        handoverProofHolds(
          r,
          const TransferHandoverProof.override(byUserId: '', reason: 'x'),
        ),
        isFalse,
      );
    });

    test('too many wrong codes pause checking for a minute', () {
      var now = t0;
      final attempts = HandoverAttempts(clock: () => now);
      for (var i = 0; i < handoverMaxWrongCodes - 1; i++) {
        attempts.wrong('r1');
      }
      expect(attempts.lockedFor('r1'), 0);
      attempts.wrong('r1');
      expect(attempts.lockedFor('r1'), greaterThan(50));
      expect(attempts.lockedFor('r2'), 0, reason: 'per transfer');
      now = now.add(handoverLockout + const Duration(seconds: 1));
      expect(attempts.lockedFor('r1'), 0);
      attempts.wrong('r1');
      attempts.accepted('r1');
      expect(attempts.lockedFor('r1'), 0);
    });

    test('delivery stage follows pickup and handover', () {
      expect(deliveryStage(_request()), DeliveryStage.readyToPickUp);
      expect(deliveryStage(_request(pickedUpAt: t0)), DeliveryStage.onTheWay);
      expect(
        deliveryStage(_request(pickedUpAt: t0, handoverAt: t0)),
        DeliveryStage.delivered,
      );
      expect(
        deliveryStage(_request(status: 'fulfilled')),
        DeliveryStage.delivered,
      );
      expect(deliveryStage(_request(receivedAt: t0)), DeliveryStage.delivered);
    });

    test('a reassigned transfer starts over for its new driver', () {
      // Driver A picked up, handed over and it was received; then the rest
      // was dispatched with driver B an hour later.
      final reassigned = t0.add(const Duration(hours: 1));
      final r = _request(pickedUpAt: t0, handoverAt: t0, receivedAt: t0)
        ..driverAssignedAt = reassigned;
      expect(transferHandedOver(r), isFalse);
      expect(transferNeedsHandover(r), isTrue);
      expect(deliveryStage(r), DeliveryStage.readyToPickUp);
      expect(currentPickupAt(r), isNull, reason: "A's pickup, not B's");

      // B picks up, then hands over.
      r.pickedUpAt = reassigned.add(const Duration(minutes: 5));
      expect(currentPickupAt(r), r.pickedUpAt);
      expect(deliveryStage(r), DeliveryStage.onTheWay);
      r.handoverAt = reassigned.add(const Duration(minutes: 30));
      expect(transferHandedOver(r), isTrue);
      expect(deliveryStage(r), DeliveryStage.delivered);

      // A receipt under B's assignment is delivered too, handover or not.
      final received = _request(receivedAt: reassigned)
        ..driverAssignedAt = reassigned;
      expect(deliveryStage(received), DeliveryStage.delivered);
    });

    test('no assignment time: any handover counts', () {
      expect(transferHandedOver(_request()), isFalse);
      expect(transferHandedOver(_request(handoverAt: t0)), isTrue);
    });
  });
}
