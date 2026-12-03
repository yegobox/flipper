import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/all_models.dart';

// flutter test test/stock_transfer_models_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

final _at = DateTime.utc(2026, 12, 2, 9, 30);

TransferReceiptClaim _claim({
  String id = 'a1',
  String line = 'l1',
  int received = 5,
  int lost = 1,
  DateTime? at,
  bool voided = false,
  String? destVariantId,
}) =>
    TransferReceiptClaim(
      id: id,
      lineId: line,
      received: received,
      lost: lost,
      device: 'dev-1',
      batch: 'b1',
      at: at ?? _at,
      voided: voided,
      destVariantId: destVariantId,
    );

TransferRraLeg _leg({
  String status = TransferRraLeg.pending,
  DateTime? attemptedAt,
  int? orgSarNo,
  String? error,
}) =>
    TransferRraLeg(
      id: 'in_b1',
      kind: TransferRraLeg.inKind,
      branchId: 'br-2',
      sarNo: 41,
      orgSarNo: orgSarNo,
      lines: const [
        TransferRraLegLine(
          itemId: 'l1',
          variantId: 'v1',
          qty: 4,
          name: 'Sugar 1kg',
        ),
      ],
      status: status,
      error: error,
      attemptedAt: attemptedAt,
    );

void main() {
  group('TransferLineReceipt', () {
    test('defaults to nothing received or lost', () {
      const r = TransferLineReceipt();
      expect(r.received, 0);
      expect(r.lost, 0);
      expect(r.destVariantId, isNull);
      expect(r.toMap(), {'received': 0, 'lost': 0});
    });

    test('round-trips through a map and copyWith', () {
      const r = TransferLineReceipt(received: 3, lost: 2, destVariantId: 'v9');
      final back = TransferLineReceipt.fromMap(r.toMap());
      expect(back.received, 3);
      expect(back.lost, 2);
      expect(back.destVariantId, 'v9');

      final changed = r.copyWith(received: 4);
      expect(changed.received, 4);
      expect(changed.lost, 2);
      expect(changed.destVariantId, 'v9');
      expect(r.copyWith(lost: 0).received, 3);
      final all = r.copyWith(received: 1, lost: 0, destVariantId: 'v2');
      expect(all.toMap(), {'received': 1, 'lost': 0, 'destVariantId': 'v2'});
    });

    test('fromMap fills missing numbers with zero', () {
      final r = TransferLineReceipt.fromMap({'received': 2.0});
      expect(r.received, 2);
      expect(r.lost, 0);
    });

    test('parseAll keeps map entries and skips the rest', () {
      expect(TransferLineReceipt.parseAll(null), isEmpty);
      expect(TransferLineReceipt.parseAll('x'), isEmpty);
      final all = TransferLineReceipt.parseAll({
        'l1': {'received': 1, 'lost': 1},
        'l2': 'bad',
      });
      expect(all.keys, ['l1']);
      expect(all['l1']!.lost, 1);
    });
  });

  group('TransferReceiptClaim', () {
    test('stores every field in its rc_ field and reads it back', () {
      final claim = _claim(destVariantId: 'v1').copyWith(
        credited: true,
        stockId: 's1',
        linked: true,
        rraSettled: false,
        voided: true,
      );
      expect(claim.field, 'rc_a1');

      final map = claim.toMap();
      expect(map, {
        'line': 'l1',
        'received': 5,
        'lost': 1,
        'device': 'dev-1',
        'batch': 'b1',
        'at': _at.toIso8601String(),
        'credited': true,
        'voided': true,
        'destVariantId': 'v1',
        'stockId': 's1',
        'linked': true,
        'rraSettled': false,
      });

      final back = TransferReceiptClaim.fromField(claim.field, map)!;
      expect(back.id, 'a1');
      expect(back.lineId, 'l1');
      expect(back.received, 5);
      expect(back.lost, 1);
      expect(back.device, 'dev-1');
      expect(back.batch, 'b1');
      expect(back.at, _at);
      expect(back.credited, isTrue);
      expect(back.voided, isTrue);
      expect(back.destVariantId, 'v1');
      expect(back.stockId, 's1');
      expect(back.linked, isTrue);
      expect(back.rraSettled, isFalse);
    });

    test('copyWith with nothing keeps the claim as it was', () {
      final claim = _claim(destVariantId: 'v1');
      final same = claim.copyWith();
      expect(same.toMap(), claim.toMap());
      expect(same.id, claim.id);
    });

    test('a new claim is uncredited, unlinked and settled', () {
      final map = _claim().toMap();
      expect(map['credited'], isFalse);
      expect(map['voided'], isFalse);
      expect(map['linked'], isFalse);
      expect(map['rraSettled'], isTrue);
      expect(map.containsKey('destVariantId'), isFalse);
      expect(map.containsKey('stockId'), isFalse);
    });

    test('a claim saved before linked/rraSettled existed counts as both', () {
      final back = TransferReceiptClaim.fromField('rc_old', {
        'line': 'l1',
        'received': 2,
        'credited': true,
      })!;
      expect(back.linked, isTrue);
      expect(back.rraSettled, isTrue);
      expect(back.lost, 0);
      expect(back.device, '');
      expect(back.batch, '');
      expect(back.at, DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
    });

    test('fromField rejects other fields and malformed values', () {
      expect(TransferReceiptClaim.fromField('status', {'line': 'l1'}), isNull);
      expect(TransferReceiptClaim.fromField('rc_x', 'not a map'), isNull);
      expect(TransferReceiptClaim.fromField('rc_x', {'received': 1}), isNull);
      expect(TransferReceiptClaim.fromField('rc_x', {'line': ''}), isNull);
    });

    test('parseDocument returns the claims oldest first, ties by id', () {
      final later = _claim(id: 'c3', at: _at.add(const Duration(minutes: 1)));
      final tieB = _claim(id: 'c2');
      final tieA = _claim(id: 'c1');
      final doc = <String, dynamic>{
        'status': 'approved',
        later.field: later.toMap(),
        tieB.field: tieB.toMap(),
        'rc_bad': 'x',
        tieA.field: tieA.toMap(),
      };
      final claims = TransferReceiptClaim.parseDocument(doc);
      expect(claims.map((c) => c.id), ['c1', 'c2', 'c3']);
    });

    test('aggregate sums the claims that stand, per line', () {
      final totals = TransferReceiptClaim.aggregate([
        _claim(id: 'c1', received: 4, lost: 1),
        _claim(id: 'c2', received: 2, lost: 0, destVariantId: 'v1'),
        _claim(id: 'c3', received: 9, lost: 9, voided: true),
        _claim(id: 'c4', line: 'l2', received: 1, lost: 0),
      ]);
      expect(totals.keys, unorderedEquals(['l1', 'l2']));
      expect(totals['l1']!.received, 6);
      expect(totals['l1']!.lost, 1);
      expect(totals['l1']!.destVariantId, 'v1');
      expect(totals['l2']!.received, 1);
      expect(totals['l2']!.destVariantId, isNull);
    });
  });

  group('TransferRraLegLine', () {
    test('round-trips through a map', () {
      const line = TransferRraLegLine(
        itemId: 'l1',
        variantId: 'v1',
        qty: 4,
        name: 'Sugar 1kg',
      );
      final back = TransferRraLegLine.fromMap(line.toMap());
      expect(back.itemId, 'l1');
      expect(back.variantId, 'v1');
      expect(back.qty, 4);
      expect(back.name, 'Sugar 1kg');
    });

    test('fromMap fills missing values', () {
      final back = TransferRraLegLine.fromMap(const {});
      expect(back.itemId, '');
      expect(back.variantId, '');
      expect(back.qty, 0);
      expect(back.name, '');
    });
  });

  group('TransferRraLeg', () {
    test('round-trips every field through a map', () {
      final leg = _leg(
        status: TransferRraLeg.failed,
        orgSarNo: 12,
        error: 'RRA down',
        attemptedAt: _at,
      );
      final map = leg.toMap();
      expect(map['orgSarNo'], 12);
      expect(map['error'], 'RRA down');
      expect(map['attemptedAt'], _at.toIso8601String());

      final back = TransferRraLeg.fromMap(map);
      expect(back.id, 'in_b1');
      expect(back.kind, TransferRraLeg.inKind);
      expect(back.branchId, 'br-2');
      expect(back.sarNo, 41);
      expect(back.orgSarNo, 12);
      expect(back.lines.single.qty, 4);
      expect(back.status, TransferRraLeg.failed);
      expect(back.error, 'RRA down');
      expect(back.attemptedAt, _at);
    });

    test('leaves optional fields out of the map', () {
      final map = _leg().toMap();
      expect(map.containsKey('orgSarNo'), isFalse);
      expect(map.containsKey('error'), isFalse);
      expect(map.containsKey('attemptedAt'), isFalse);
      expect(map['status'], TransferRraLeg.pending);
    });

    test('fromMap defaults a bare map to a pending out leg', () {
      final back = TransferRraLeg.fromMap({
        'lines': [
          {'itemId': 'l1', 'qty': 1},
          'bad',
        ],
      });
      expect(back.id, '');
      expect(back.kind, TransferRraLeg.outKind);
      expect(back.sarNo, 0);
      expect(back.orgSarNo, isNull);
      expect(back.status, TransferRraLeg.pending);
      expect(back.attemptedAt, isNull);
      expect(back.lines, hasLength(1));
      expect(TransferRraLeg.fromMap({'lines': 'x'}).lines, isEmpty);
    });

    test('isSynced and isDone', () {
      expect(_leg().isSynced, isFalse);
      expect(_leg().isDone, isFalse);
      expect(_leg(status: TransferRraLeg.synced).isSynced, isTrue);
      expect(_leg(status: TransferRraLeg.synced).isDone, isTrue);
      expect(_leg(status: TransferRraLeg.dropped).isSynced, isFalse);
      expect(_leg(status: TransferRraLeg.dropped).isDone, isTrue);
    });

    test('isLeased only while a posting lease runs', () {
      final now = _at.add(const Duration(minutes: 1));
      expect(
        _leg(status: TransferRraLeg.posting, attemptedAt: _at).isLeased(now),
        isTrue,
      );
      expect(
        _leg(status: TransferRraLeg.posting, attemptedAt: _at)
            .isLeased(_at.add(TransferRraLeg.postingLease)),
        isFalse,
      );
      expect(_leg(status: TransferRraLeg.posting).isLeased(now), isFalse);
      expect(
        _leg(status: TransferRraLeg.failed, attemptedAt: _at).isLeased(now),
        isFalse,
      );
    });

    test('copyWith replaces status, lines and time, and clears the error', () {
      final leg = _leg(error: 'old', orgSarNo: 3);
      final next = leg.copyWith(
        status: TransferRraLeg.posting,
        attemptedAt: _at,
        lines: const [],
      );
      expect(next.status, TransferRraLeg.posting);
      expect(next.attemptedAt, _at);
      expect(next.lines, isEmpty);
      expect(next.error, isNull);
      expect(next.orgSarNo, 3);
      expect(next.sarNo, leg.sarNo);

      final kept = leg.copyWith(error: 'new');
      expect(kept.status, leg.status);
      expect(kept.lines, hasLength(1));
      expect(kept.error, 'new');
    });

    test('parseAll keeps map entries and skips the rest', () {
      expect(TransferRraLeg.parseAll(null), isEmpty);
      expect(TransferRraLeg.parseAll({'a': 1}), isEmpty);
      final legs = TransferRraLeg.parseAll([_leg().toMap(), 'bad', 3]);
      expect(legs.single.id, 'in_b1');
    });
  });

  group('InventoryRequest transfer fields', () {
    test('default to empty collections', () {
      final request = InventoryRequest(branchId: 'br-2');
      expect(request.id, isNotEmpty);
      expect(request.receiptRequired, isNull);
      expect(request.destVariants, isEmpty);
      expect(request.receipts, isEmpty);
      expect(request.receiptClaims, isEmpty);
      expect(request.rraOutLegs, isEmpty);
      expect(request.rraInLegs, isEmpty);
      expect(request.receivedAt, isNull);
      expect(request.receivedBy, isNull);
    });

    InventoryRequest full() => InventoryRequest(
          id: 'r1',
          mainBranchId: 'br-1',
          subBranchId: 'br-2',
          branchId: 'br-2',
          createdAt: _at,
          updatedAt: _at,
          status: 'approved',
          approvedBy: 'u1',
          approvedAt: _at,
          receiptRequired: true,
          destVariants: {'l1': 'v1'},
          receipts: {'l1': const TransferLineReceipt(received: 4, lost: 1)},
          receiptClaims: [_claim()],
          receivedAt: _at,
          receivedBy: 'u2',
          rraOutLegs: [_leg()],
          rraInLegs: [_leg(status: TransferRraLeg.synced)],
        );

    test('copyWith keeps the transfer fields in fresh collections', () async {
      final request = full();
      final copy = await request.copyWith();
      expect(copy.id, 'r1');
      expect(copy.receiptRequired, isTrue);
      expect(copy.destVariants, {'l1': 'v1'});
      expect(copy.receipts['l1']!.received, 4);
      expect(copy.receiptClaims.single.id, 'a1');
      expect(copy.receivedAt, _at);
      expect(copy.receivedBy, 'u2');
      expect(copy.rraOutLegs.single.status, TransferRraLeg.pending);
      expect(copy.rraInLegs.single.isSynced, isTrue);

      copy.destVariants['l2'] = 'v2';
      copy.receiptClaims.clear();
      expect(request.destVariants, hasLength(1));
      expect(request.receiptClaims, hasLength(1));
    });

    test('copyWithReceipts swaps only the receipts', () {
      final request = full();
      final next = request.copyWithReceipts({
        'l1': const TransferLineReceipt(received: 5),
      });
      expect(next.id, 'r1');
      expect(next.status, 'approved');
      expect(next.mainBranchId, 'br-1');
      expect(next.subBranchId, 'br-2');
      expect(next.approvedBy, 'u1');
      expect(next.receiptRequired, isTrue);
      expect(next.destVariants, {'l1': 'v1'});
      expect(next.receipts['l1']!.received, 5);
      expect(next.receivedBy, 'u2');
      expect(next.rraOutLegs, hasLength(1));
      expect(next.rraInLegs, hasLength(1));
      expect(request.receipts['l1']!.received, 4);
    });
  });

  group('InventoryRequest driver handover fields', () {
    InventoryRequest withDriver() => InventoryRequest(
          id: 'r2',
          branchId: 'br-2',
          status: 'approved',
          driverUserId: 'd1',
          driverName: 'Jean N.',
          driverAssignedAt: _at,
          handoverSecret: 'JBSWY3DPEHPK3PXP',
          pickedUpAt: _at.add(const Duration(minutes: 5)),
          driverConfirmedAt: _at.add(const Duration(hours: 1)),
          handoverAt: _at.add(const Duration(minutes: 59)),
          handoverMethod: 'qr',
          handedOverBy: 'u2',
          handoverOverrideBy: 'm1',
          handoverOverrideReason: 'Phone dead',
        );

    test('default to unset', () {
      final request = InventoryRequest(branchId: 'br-2');
      expect(request.driverUserId, isNull);
      expect(request.driverName, isNull);
      expect(request.driverAssignedAt, isNull);
      expect(request.handoverSecret, isNull);
      expect(request.pickedUpAt, isNull);
      expect(request.driverConfirmedAt, isNull);
      expect(request.handoverAt, isNull);
      expect(request.handoverMethod, isNull);
      expect(request.handedOverBy, isNull);
      expect(request.handoverOverrideBy, isNull);
      expect(request.handoverOverrideReason, isNull);
    });

    test('copyWith keeps every driver field', () async {
      final copy = await withDriver().copyWith();
      expect(copy.driverUserId, 'd1');
      expect(copy.driverName, 'Jean N.');
      expect(copy.driverAssignedAt, _at);
      expect(copy.handoverSecret, 'JBSWY3DPEHPK3PXP');
      expect(copy.pickedUpAt, _at.add(const Duration(minutes: 5)));
      expect(copy.driverConfirmedAt, _at.add(const Duration(hours: 1)));
      expect(copy.handoverAt, _at.add(const Duration(minutes: 59)));
      expect(copy.handoverMethod, 'qr');
      expect(copy.handedOverBy, 'u2');
      expect(copy.handoverOverrideBy, 'm1');
      expect(copy.handoverOverrideReason, 'Phone dead');
    });

    test('copyWithReceipts keeps who carries it and the handover', () {
      final next = withDriver().copyWithReceipts(const {});
      expect(next.driverUserId, 'd1');
      expect(next.driverName, 'Jean N.');
      expect(next.handoverSecret, 'JBSWY3DPEHPK3PXP');
      expect(next.handoverAt, _at.add(const Duration(minutes: 59)));
    });
  });
}
