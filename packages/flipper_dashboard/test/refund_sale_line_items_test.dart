import 'dart:async';

import 'package:flipper_dashboard/widgets/sale_line_items.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/sale_exchange.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';

import 'test_helpers/mocks.dart';

class _MockCapella extends Mock implements DatabaseSyncInterface {}

// flutter test test/refund_sale_line_items_test.dart
//
// The Transaction dialog (Transaction Reports → a sale) lists what was sold,
// like the parked-ticket review panel: name, qty x price, line total.
//
// TransactionItem() fills a missing createdAt with now(); synced rows can
// still have none, so _line sets it after construction.

TransactionItem _line(
  String name, {
  num qty = 1,
  num price = 1000,
  int? at = 0,
  num? dcAmt,
  num? dcRt,
  num? totAmt,
  bool noBranch = false,
  bool? doneWithTransaction,
}) => TransactionItem(
  name: name,
  transactionId: 'sale',
  variantId: 'v-$name',
  branchId: noBranch ? null : 'b1',
  doneWithTransaction: doneWithTransaction,
  dcRt: dcRt,
  qty: qty,
  price: price,
  discount: 0,
  dcAmt: dcAmt,
  totAmt: totAmt,
  prc: price,
  ttCatCd: 'B',
  active: true,
  createdAt: at == null ? null : DateTime.utc(2026, 12, 16, 9, at),
)..createdAt = at == null ? null : DateTime.utc(2026, 12, 16, 9, at);

ITransaction _tx({
  String id = 'row',
  String? originalTransactionId,
  String? exchangeId,
}) => ITransaction(
  id: id,
  agentId: 'agent-1',
  branchId: 'b1',
  status: COMPLETE,
  transactionType: 'CS',
  paymentType: 'CASH',
  cashReceived: 1000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  originalTransactionId: originalTransactionId,
  exchangeId: exchangeId,
);

Widget _app(Widget child, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        localizationsDelegates: FlipperAppLocalizations.localizationsDelegates,
        supportedLocales: FlipperAppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(width: 440, child: child),
          ),
        ),
      ),
    );

Future<void> _pump(
  WidgetTester tester,
  SaleLinesFetch fetch, {
  String transactionId = 'sale',
}) async {
  await tester.pumpWidget(
    _app(
      SaleLineItems(
        transactionId: transactionId,
        currency: 'RWF',
        fetchLines: fetch,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows each line with qty x price and its total', (tester) async {
    await _pump(
      tester,
      (_) async => [
        _line('Bleach', qty: 2, price: 1500, at: 2),
        _line('Mop Head', qty: 1.5, price: 4000, at: 1),
      ],
    );

    expect(find.text('ITEMS · 2'), findsOneWidget);
    expect(find.text('2 x RWF 1,500.00'), findsOneWidget);
    expect(find.text('RWF 3,000.00'), findsOneWidget);
    expect(find.text('1.50 x RWF 4,000.00'), findsOneWidget);
    expect(find.text('RWF 6,000.00'), findsOneWidget);
    // Oldest line first.
    expect(
      tester.getTopLeft(find.text('Mop Head')).dy,
      lessThan(tester.getTopLeft(find.text('Bleach')).dy),
    );
  });

  testWidgets('a discounted line shows what was paid', (tester) async {
    await _pump(
      tester,
      (_) async => [
        _line('Bleach', qty: 2, price: 1500, dcAmt: 300, totAmt: 2700),
        _line('Mop Head', qty: 1, price: 4000, dcRt: 10),
      ],
    );

    expect(find.text('RWF 2,700.00'), findsOneWidget);
    expect(find.text('RWF 3,600.00'), findsOneWidget);
    expect(find.text('RWF 3,000.00'), findsNothing);
  });

  testWidgets('a long sale shows 4 lines and expands to all', (tester) async {
    await _pump(
      tester,
      (_) async => [for (var i = 0; i < 6; i++) _line('Item $i', at: i)],
    );

    expect(find.text('ITEMS · 6'), findsOneWidget);
    expect(find.text('Item 3'), findsOneWidget);
    expect(find.text('Item 4'), findsNothing);

    await tester.tap(find.text('Show all 6 items'));
    await tester.pumpAndSettle();
    expect(find.text('Item 5'), findsOneWidget);

    await tester.tap(find.text('Show less'));
    await tester.pumpAndSettle();
    expect(find.text('Item 4'), findsNothing);
  });

  testWidgets('says so when the sale has no lines', (tester) async {
    await _pump(tester, (_) async => const <TransactionItem>[]);
    expect(find.text('No items recorded for this sale.'), findsOneWidget);
  });

  testWidgets('a read failure shows the empty state, not an error', (
    tester,
  ) async {
    await _pump(tester, (_) async => throw StateError('ditto closed'));
    expect(find.text('No items recorded for this sale.'), findsOneWidget);
  });

  testWidgets('reloads when it is pointed at another transaction', (
    tester,
  ) async {
    final asked = <String>[];
    Future<List<TransactionItem>> fetch(String id) async {
      asked.add(id);
      return [_line('Line of $id')];
    }

    await _pump(tester, fetch, transactionId: 'a');
    expect(find.text('Line of a'), findsOneWidget);

    await _pump(tester, fetch, transactionId: 'b');
    expect(asked, ['a', 'b']);
    expect(find.text('Line of b'), findsOneWidget);
    expect(find.text('Line of a'), findsNothing);
  });

  group('saleLinesFallbackId', () {
    test('a copy or refund falls back to its original', () {
      expect(saleLinesFallbackId(_tx(originalTransactionId: 'sale')), 'sale');
    });

    test('an exchange return never falls back', () {
      expect(
        saleLinesFallbackId(
          _tx(originalTransactionId: 'sale', exchangeId: 'ex-1'),
        ),
        isNull,
      );
    });

    test('a row that is its own original, or has none, does not', () {
      expect(
        saleLinesFallbackId(_tx(id: 'sale', originalTransactionId: 'sale')),
        isNull,
      );
      expect(saleLinesFallbackId(_tx(originalTransactionId: '  ')), isNull);
      expect(saleLinesFallbackId(_tx()), isNull);
      expect(saleLinesFallbackId(null), isNull);
    });
  });

  group('loadSaleLines', () {
    test('a row without lines reads the fallback sale', () async {
      final asked = <String>[];
      final lines = await loadSaleLines(
        transactionId: 'copy',
        fallbackTransactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return id == 'sale' ? [_line('Bleach')] : const <TransactionItem>[];
        },
      );
      expect(asked, ['copy', 'sale']);
      expect(lines.single.name, 'Bleach');
    });

    test('a row with its own lines never reads the fallback', () async {
      final asked = <String>[];
      await loadSaleLines(
        transactionId: 'copy',
        fallbackTransactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return [_line('Bleach')];
        },
      );
      expect(asked, ['copy']);
    });

    test('a fallback equal to the row itself is not read twice', () async {
      final asked = <String>[];
      await loadSaleLines(
        transactionId: 'sale',
        fallbackTransactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return const <TransactionItem>[];
        },
      );
      expect(asked, ['sale']);
    });

    test('lines with no date sort first', () async {
      final lines = await loadSaleLines(
        transactionId: 'sale',
        fetch: (_) async => [_line('Dated', at: 5), _line('Undated', at: null)],
      );
      expect(lines.map((l) => l.name), ['Undated', 'Dated']);
    });

    test('a stalled read gives up and returns no lines', () async {
      final lines = await loadSaleLines(
        transactionId: 'sale',
        fetch: (_) => Completer<List<TransactionItem>>().future,
        readTimeout: const Duration(milliseconds: 20),
      );
      expect(lines, isEmpty);
    });
  });

  group('paidLineTotal (shared with item exchange)', () {
    test('uses the stored total after discount', () {
      expect(
        paidLineTotal(_line('x', qty: 2, price: 1500, dcRt: 10, totAmt: 2700)),
        2700,
      );
    });

    test('without a stored total, takes the rate discount off', () {
      expect(paidLineTotal(_line('x', qty: 2, price: 1500, dcRt: 10)), 2700);
      expect(paidLineTotal(_line('x', qty: 2, price: 1500)), 3000);
    });

    test('a 100% discount with no dcAmt is free', () {
      expect(paidLineTotal(_line('x', qty: 2, price: 1500, dcRt: 100)), 0);
    });

    test('a zero stored total (old copy rows) is not trusted', () {
      expect(paidLineTotal(_line('x', qty: 2, price: 1500, totAmt: 0)), 3000);
    });
  });

  group('read through transactionLinesProvider (no fetchLines)', () {
    Future<void> pumpReal(WidgetTester tester, Override override) async {
      await tester.pumpWidget(
        _app(
          const SaleLineItems(transactionId: 'ret', currency: 'RWF'),
          overrides: [override],
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows done and branchless lines', (tester) async {
      await pumpReal(
        tester,
        transactionLinesProvider.overrideWith(
          (ref, id) async => [
            _line('Returned $id', doneWithTransaction: true),
            _line('No branch', noBranch: true, at: 1),
          ],
        ),
      );
      expect(find.text('Returned ret'), findsOneWidget);
      expect(find.text('No branch'), findsOneWidget);
    });

    testWidgets('a provider error shows the empty state', (tester) async {
      await pumpReal(
        tester,
        transactionLinesProvider.overrideWith(
          (ref, id) async => throw StateError('ditto closed'),
        ),
      );
      expect(find.text('No items recorded for this sale.'), findsOneWidget);
    });

    testWidgets('closing before the first value disposes the provider', (
      tester,
    ) async {
      var disposed = false;
      final never = Completer<List<TransactionItem>>();
      final override = transactionLinesProvider.overrideWith((ref, id) {
        ref.onDispose(() => disposed = true);
        return never.future;
      });

      await tester.pumpWidget(
        _app(
          const SaleLineItems(transactionId: 'ret', currency: 'RWF'),
          overrides: [override],
        ),
      );
      await tester.pump();
      expect(find.text('…'), findsWidgets);
      expect(disposed, isFalse);

      // Same ProviderScope, dialog closed.
      await tester.pumpWidget(_app(const SizedBox(), overrides: [override]));
      await tester.pump();
      expect(disposed, isTrue);

      // The abandoned read's 5 s timeout still fires once, into the empty
      // catch; let it run out so no timer outlives the test.
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('transactionLinesProvider', () {
    late _MockCapella capella;

    setUp(() async {
      await getIt.reset();
      capella = _MockCapella();
      final strategy = MockSyncStrategy();
      getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
      when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);
      when(
        () => capella.transactionItems(
          transactionId: any(named: 'transactionId'),
          active: any(named: 'active'),
          doneWithTransaction: any(named: 'doneWithTransaction'),
          branchId: any(named: 'branchId'),
        ),
      ).thenAnswer(
        (_) async => [
          _line('Returned', doneWithTransaction: true),
          _line('No branch', noBranch: true),
        ],
      );
    });

    tearDown(() => getIt.reset());

    test('reads by transaction only: no branch, no done filter', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.listen(transactionLinesProvider('ret'), (_, __) {});
      final lines = await container.read(
        transactionLinesProvider('ret').future,
      );

      expect(lines.map((l) => l.name), ['Returned', 'No branch']);
      final captured = verify(
        () => capella.transactionItems(
          transactionId: 'ret',
          active: true,
          doneWithTransaction: captureAny(named: 'doneWithTransaction'),
          branchId: captureAny(named: 'branchId'),
        ),
      ).captured;
      expect(captured, [null, null]);
    });
  });

  test('initials', () {
    expect(saleLineInitials('Mop Head'), 'MH');
    expect(saleLineInitials('bleach'), 'BL');
    expect(saleLineInitials('x'), 'X');
    expect(saleLineInitials('   '), '??');
    expect(saleLineInitials(''), '??');
  });

  test('quantity label drops .0 on whole units', () {
    expect(saleLineQtyLabel(2), '2');
    expect(saleLineQtyLabel(2.0), '2');
    expect(saleLineQtyLabel(1.5), '1.50');
  });
}
