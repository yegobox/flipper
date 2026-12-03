import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/utils/ordering_cart.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

/// Capella's real `getTransaction`, on a fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  final FakeDitto fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  final Talker talker = Talker();
}

const _branch = 'branch-1';

Map<String, dynamic> _doc(
  String id, {
  String branchId = _branch,
  bool isExpense = true,
  String status = PENDING,
}) => {
  '_id': id,
  'id': id,
  'branchId': branchId,
  'agentId': 'agent-1',
  'status': status,
  'isExpense': isExpense,
  'isIncome': !isExpense,
  'transactionType': isExpense ? 'purchase' : 'sale',
  'subTotal': 0,
  'cashReceived': 0,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

ITransaction _row(
  String id, {
  String branchId = _branch,
  bool isExpense = true,
  String status = PENDING,
}) => ITransaction(
  id: id,
  branchId: branchId,
  agentId: 'agent-1',
  status: status,
  isExpense: isExpense,
  isIncome: !isExpense,
  transactionType: isExpense ? 'purchase' : 'sale',
  subTotal: 0,
  cashReceived: 0,
  customerChangeDue: 0,
  paymentType: 'Cash',
  receiptType: 'NS',
  createdAt: DateTime.utc(2026, 12, 3, 8),
  updatedAt: DateTime.utc(2026, 12, 3, 8),
);

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  setUp(() {
    ditto = FakeDitto();
    capella = _Capella(ditto);
  });

  Future<ITransaction?> resolve({
    ITransaction? screen,
    String? shownId,
    ITransaction? cached,
    String? branchId = _branch,
  }) => resolveOrderingCart(
    screen: screen,
    shownId: shownId,
    cached: cached,
    branchId: branchId,
    getTransaction: capella.getTransaction,
  );

  group('isOrderingCart', () {
    test('only a pending purchase cart on this branch', () {
      expect(isOrderingCart(_row('c'), branchId: _branch), isTrue);
      expect(isOrderingCart(null, branchId: _branch), isFalse);
      expect(
        isOrderingCart(_row('c', isExpense: false), branchId: _branch),
        isFalse,
      );
      expect(
        isOrderingCart(_row('c', status: COMPLETE), branchId: _branch),
        isFalse,
      );
      expect(
        isOrderingCart(_row('c', branchId: 'other'), branchId: _branch),
        isFalse,
      );
      expect(isOrderingCart(_row('c'), branchId: null), isFalse);
      expect(isOrderingCart(_row('c'), branchId: ''), isFalse);
    });
  });

  group('resolveOrderingCart', () {
    // The reported bug: the screen held a newer, empty pending row while the
    // cart panel showed the one with the lines.
    test('the cart the panel shows wins over the screen\'s row', () async {
      final shown = _row('with-lines');
      expect(
        await resolve(
          screen: _row('newer-empty'),
          shownId: 'with-lines',
          cached: shown,
        ),
        same(shown),
      );
      expect(ditto.store.executed, isEmpty);
    });

    test('the screen\'s row, when it is the one shown', () async {
      final screen = _row('c1');
      expect(
        await resolve(screen: screen, shownId: 'c1', cached: _row('c2')),
        same(screen),
      );
    });

    test('a shown cart neither side holds is read on this branch', () async {
      ditto.store.seed('transactions', _doc('c9'));

      final cart = await resolve(shownId: 'c9', cached: _row('c1'));

      expect(cart?.id, 'c9');
      expect(cart?.branchId, _branch);
    });

    test('the read is scoped to the branch: no branch, no read', () async {
      ditto.store.seed('transactions', _doc('c9'));
      // Capella filters on branchId, so a read without one finds nothing.
      expect(await capella.getTransaction(id: 'c9'), isNull);

      final cached = _row('c1');
      expect(
        await resolve(shownId: 'c9', cached: cached, branchId: null),
        isNull,
        reason: 'without a branch nothing can be checked as this branch\'s',
      );
    });

    test('a pinned POS sale is never taken as the purchase cart', () async {
      ditto.store.seed('transactions', _doc('sale-1', isExpense: false));
      final cached = _row('c1');

      // Shown id is the sale: neither screen nor cache holds it, the read
      // finds a sale, so the purchase cart in the cache is used.
      expect(await resolve(shownId: 'sale-1', cached: cached), same(cached));
      // Held on screen too: still refused.
      expect(
        await resolve(
          screen: _row('sale-1', isExpense: false),
          shownId: 'sale-1',
          cached: cached,
        ),
        same(cached),
      );
    });

    test('a completed or other-branch row is refused', () async {
      ditto.store.seed('transactions', _doc('done', status: COMPLETE));
      ditto.store.seed('transactions', _doc('there', branchId: 'branch-2'));

      expect(await resolve(shownId: 'done'), isNull);
      expect(await resolve(shownId: 'there'), isNull);
    });

    test('falls back to the screen, then the cache', () async {
      final screen = _row('s');
      final cached = _row('c');
      expect(await resolve(shownId: 'gone', screen: screen), same(screen));
      expect(await resolve(shownId: '', cached: cached), same(cached));
      expect(
        await resolve(
          screen: _row('s', isExpense: false),
          shownId: null,
          cached: cached,
        ),
        same(cached),
      );
      expect(await resolve(shownId: null), isNull);
    });
  });
}
