import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test --no-pub test/rra_reg_state_store_test.dart
//
// What a variant's Ditto document says about its RRA registration. The
// DQL itself runs against a real store in rra_reg_state_store_ditto_test.dart.

void main() {
  group('RraRegSnapshot.fromDoc', () {
    test('reads Ditto numbers and booleans in any form', () {
      final snap = RraRegSnapshot.fromDoc({
        'rraRegState': 'itemSaved',
        'rraOpeningQty': '12.5',
        'rraSarNo': 7.0,
        'stockSynchronized': 'false',
        'ebmSynced': false,
        'itemCd': 'RW2CTBJ0000001',
        'rraStockIn': 'sending',
      });
      expect(snap.state, RraRegState.itemSaved);
      expect(snap.stockIn, RraStockIn.sending);
      expect(snap.openingQty, 12.5);
      expect(snap.sarNo, 7);
      expect(snap.stockSynchronized, isFalse);
      expect(snap.ebmSynced, isFalse);
      expect(snap.itemCd, 'RW2CTBJ0000001');
    });

    test('anything else is null, including a state Supabase would reject', () {
      final snap = RraRegSnapshot.fromDoc({
        'rraRegState': 'ItemSaved',
        'rraOpeningQty': 'n/a',
        'stockSynchronized': 'maybe',
        'ebmSynced': 'TRUE',
        'rraStockIn': 'Accepted',
      });
      expect(snap.stockIn, isNull);
      expect(snap.state, isNull);
      expect(snap.openingQty, isNull);
      expect(snap.sarNo, isNull);
      expect(snap.stockSynchronized, isNull);
      expect(snap.ebmSynced, isTrue);
      expect(snap.itemCd, isNull);
    });
  });

  group('RraRegSnapshot states', () {
    const legacy = RraRegSnapshot(
      stockSynchronized: false,
      itemCd: 'RW2CTBJ0000001',
    );

    test('done: the state says so, or RRA has the item in full', () {
      expect(const RraRegSnapshot(state: RraRegState.done).isDone, isTrue);
      expect(const RraRegSnapshot(ebmSynced: true).isDone, isTrue);
      expect(
        const RraRegSnapshot(state: RraRegState.itemSaved).isDone,
        isFalse,
      );
    });

    test('legacy half-registered: no state, saveItems passed, stock not', () {
      expect(legacy.legacyHalfRegistered, isTrue);
      expect(legacy.itemSaved, isTrue);
      expect(legacy.resumable, isTrue);
      for (final other in const [
        RraRegSnapshot(stockSynchronized: false, itemCd: ' '),
        RraRegSnapshot(stockSynchronized: false),
        RraRegSnapshot(stockSynchronized: true, itemCd: 'X'),
        RraRegSnapshot(itemCd: 'X'),
        RraRegSnapshot(ebmSynced: true, stockSynchronized: false, itemCd: 'X'),
        RraRegSnapshot(
          state: RraRegState.pending,
          stockSynchronized: false,
          itemCd: 'X',
        ),
      ]) {
        expect(other.legacyHalfRegistered, isFalse);
      }
    });

    test('resumable: pending or itemSaved, never a plain legacy item', () {
      expect(
        const RraRegSnapshot(state: RraRegState.pending).resumable,
        isTrue,
      );
      expect(
        const RraRegSnapshot(state: RraRegState.pending).itemSaved,
        isFalse,
      );
      expect(
        const RraRegSnapshot(state: RraRegState.itemSaved).resumable,
        isTrue,
      );
      expect(const RraRegSnapshot().resumable, isFalse);
      expect(const RraRegSnapshot(state: RraRegState.done).resumable, isFalse);
    });
  });

  group('leases', () {
    final now = DateTime.utc(2027, 1, 2, 9);

    test('read from the document, in any form', () {
      final snap = RraRegSnapshot.fromDoc({
        'rraLeaseBy': 'till-a',
        'rraLeaseUntil': '2027-01-02T09:05:00.000Z',
      });
      expect(snap.leaseBy, 'till-a');
      expect(snap.leaseUntil, DateTime.utc(2027, 1, 2, 9, 5));
      expect(
        RraRegSnapshot.fromDoc({'rraLeaseUntil': 'soon'}).leaseUntil,
        isNull,
      );
    });

    test('only another till\'s lease that has not run out keeps off', () {
      final until = now.add(const Duration(minutes: 1));
      expect(
        RraRegSnapshot(leaseBy: 'b', leaseUntil: until).leasedByOther('a', now),
        isTrue,
      );
      for (final snap in [
        RraRegSnapshot(leaseBy: 'a', leaseUntil: until),
        RraRegSnapshot(leaseBy: 'b', leaseUntil: now),
        const RraRegSnapshot(leaseBy: 'b'),
        RraRegSnapshot(leaseUntil: until),
      ]) {
        expect(snap.leasedByOther('a', now), isFalse);
      }
    });
  });

  group('DittoRraRegStateStore without Ditto', () {
    final store = DittoRraRegStateStore(null);

    test('reads nothing and writes nothing', () async {
      expect(await store.read('v1'), isNull);
      await store.write('v1', state: RraRegState.pending);
      expect(
        await store.candidates('b1', legacyCutoff: DateTime.utc(2027)),
        isEmpty,
      );
    });
  });
}
