import 'package:flipper_dashboard/Refund.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/refund_sale_line_items_test.dart
//
// The Transaction dialog (Transaction Reports → a sale) lists what was sold,
// like the parked-ticket review panel: name, qty x price, line total.

TransactionItem _line(
  String name, {
  num qty = 1,
  num price = 1000,
  int at = 0,
}) => TransactionItem(
  name: name,
  transactionId: 'sale',
  variantId: 'v-$name',
  branchId: 'b1',
  qty: qty,
  price: price,
  discount: 0,
  prc: price,
  ttCatCd: 'B',
  active: true,
  createdAt: DateTime.utc(2026, 12, 16, 9, at),
);

Future<void> _pump(
  WidgetTester tester,
  Future<List<TransactionItem>> Function(String) fetch, {
  String? originalTransactionId,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: FlipperAppLocalizations.localizationsDelegates,
      supportedLocales: FlipperAppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 440,
            child: SaleLineItems(
              transactionId: 'sale',
              originalTransactionId: originalTransactionId,
              currency: 'RWF',
              fetchLines: fetch,
            ),
          ),
        ),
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
    expect(find.text('Bleach'), findsOneWidget);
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

  group('loadSaleLines', () {
    test('a copy without lines falls back to the original sale', () async {
      final asked = <String>[];
      final lines = await loadSaleLines(
        transactionId: 'copy',
        originalTransactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return id == 'sale' ? [_line('Bleach')] : const <TransactionItem>[];
        },
      );
      expect(asked, ['copy', 'sale']);
      expect(lines.single.name, 'Bleach');
    });

    test('a row with its own lines never reads the original', () async {
      final asked = <String>[];
      await loadSaleLines(
        transactionId: 'copy',
        originalTransactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return [_line('Bleach')];
        },
      );
      expect(asked, ['copy']);
    });

    test('no original id means no second read', () async {
      final asked = <String>[];
      final lines = await loadSaleLines(
        transactionId: 'sale',
        fetch: (id) async {
          asked.add(id);
          return const <TransactionItem>[];
        },
      );
      expect(asked, ['sale']);
      expect(lines, isEmpty);
    });
  });

  test('quantity label drops .0 on whole units', () {
    expect(saleLineQtyLabel(2), '2');
    expect(saleLineQtyLabel(2.0), '2');
    expect(saleLineQtyLabel(1.5), '1.50');
  });
}
