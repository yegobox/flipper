import 'package:flipper_dashboard/view_models/ordering_view_model.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';

ITransaction _cart(String id) => ITransaction(
  id: id,
  status: 'pending',
  transactionType: 'purchase',
  subTotal: 0,
  paymentType: 'Cash',
  cashReceived: 0,
  customerChangeDue: 0,
  createdAt: DateTime(2026, 12, 3),
  receiptType: 'NS',
  updatedAt: DateTime(2026, 12, 3),
  isIncome: false,
  isExpense: true,
  branchId: 'b1',
  agentId: null,
);

void main() {
  group('resolveOrderingCart', () {
    // The reported bug: the screen held a newer, empty pending row while the
    // cart panel showed the one with the lines. The panel's cart must win.
    test('the cart the panel shows wins over the screen\'s row', () async {
      final shown = _cart('with-lines');
      final loads = <String>[];

      final cart = await resolveOrderingCart(
        screen: _cart('newer-empty'),
        shownId: 'with-lines',
        cached: shown,
        load: (id) async {
          loads.add(id);
          return null;
        },
      );

      expect(cart, same(shown));
      expect(loads, isEmpty);
    });

    test('the screen\'s row is used when it is the one shown', () async {
      final screen = _cart('c1');
      final cart = await resolveOrderingCart(
        screen: screen,
        shownId: 'c1',
        cached: _cart('other'),
        load: (_) async => fail('no read needed'),
      );
      expect(cart, same(screen));
    });

    test('a shown cart neither side holds is read by id', () async {
      final loaded = _cart('c9');
      final loads = <String>[];

      final cart = await resolveOrderingCart(
        screen: null,
        shownId: 'c9',
        cached: _cart('c1'),
        load: (id) async {
          loads.add(id);
          return loaded;
        },
      );

      expect(cart, same(loaded));
      expect(loads, ['c9']);
    });

    test('falls back to what it has when the read finds nothing', () async {
      final screen = _cart('c1');
      expect(
        await resolveOrderingCart(
          screen: screen,
          shownId: 'gone',
          load: (_) async => null,
        ),
        same(screen),
      );
      final cached = _cart('c2');
      expect(
        await resolveOrderingCart(
          screen: null,
          shownId: 'gone',
          cached: cached,
          load: (_) async => null,
        ),
        same(cached),
      );
    });

    test('with no shown cart: the screen\'s, then the cached', () async {
      final cached = _cart('c2');
      expect(
        await resolveOrderingCart(
          screen: null,
          shownId: '',
          cached: cached,
          load: (_) async => fail('no id to read'),
        ),
        same(cached),
      );
      expect(
        await resolveOrderingCart(
          screen: null,
          shownId: null,
          load: (_) async => fail('no id to read'),
        ),
        isNull,
      );
    });
  });
}
