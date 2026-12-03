import 'package:flipper_dashboard/services/transfer_cart_guard.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

TransactionItem _line(String id, num qty, {bool active = true}) =>
    TransactionItem(
      id: id,
      name: id,
      qty: qty,
      price: 100,
      discount: 0,
      prc: 100,
      ttCatCd: 'B',
      active: active,
    );

void main() {
  group('sameTransferLines', () {
    test('same lines and quantities, any order', () {
      expect(
        sameTransferLines(
          [_line('a', 2), _line('b', 1)],
          [_line('b', 1), _line('a', 2)],
        ),
        isTrue,
      );
    });

    test('a changed quantity, a new line or a removed one differ', () {
      final before = [_line('a', 2), _line('b', 1)];
      expect(
        sameTransferLines(before, [_line('a', 3), _line('b', 1)]),
        isFalse,
      );
      expect(
        sameTransferLines(before, [
          _line('a', 2),
          _line('b', 1),
          _line('c', 1),
        ]),
        isFalse,
      );
      expect(sameTransferLines(before, [_line('a', 2)]), isFalse);
      expect(
        sameTransferLines(before, [_line('a', 2), _line('c', 1)]),
        isFalse,
      );
    });
  });

  group('transferCartStillOurs', () {
    final captured = [_line('a', 2), _line('b', 1)];

    bool check({
      String? takenOver,
      String? pending = 'txn-1',
      List<TransactionItem>? now,
      bool activeOnly = false,
    }) {
      final container = ProviderContainer(
        overrides: [
          pinnedCartTakenOverIdProvider.overrideWithValue(takenOver),
          posCartPendingTransactionIdProvider(false).overrideWithValue(pending),
          posCartDisplayItemsProvider.overrideWithValue(now ?? captured),
        ],
      );
      addTearDown(container.dispose);
      return transferCartStillOurs(
        container.read,
        transactionId: 'txn-1',
        items: captured,
        activeOnly: activeOnly,
      );
    }

    test('the same cart, still this till\'s: go on', () {
      expect(check(), isTrue);
    });

    test('another till took the ticket over: stop', () {
      expect(check(takenOver: 'txn-1'), isFalse);
      expect(check(takenOver: 'txn-9'), isTrue, reason: 'another ticket');
    });

    test('a different cart, or none, is pending now: stop', () {
      expect(check(pending: 'txn-2'), isFalse);
      expect(check(pending: null), isFalse);
    });

    test('lines changed while the sheet was open: stop', () {
      expect(check(now: [_line('a', 1), _line('b', 1)]), isFalse);
    });

    test('inactive lines are left out when the caller leaves them out', () {
      final now = [_line('a', 2), _line('b', 1), _line('x', 4, active: false)];
      expect(check(now: now, activeOnly: true), isTrue);
      expect(check(now: now), isFalse);
    });
  });
}
