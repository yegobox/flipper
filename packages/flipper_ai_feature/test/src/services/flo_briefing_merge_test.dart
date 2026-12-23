import 'package:flipper_ai_feature/src/models/flo_models.dart';
import 'package:flipper_ai_feature/src/services/flo_local_briefing_service.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/sync/capella/capella_sync.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';

import '../../helpers/mocks.dart';

class _MockCapella extends Mock implements CapellaSync {}

final _start = DateTime(2026, 12, 22);
final _end = DateTime(2026, 12, 23);

ITransaction _txn({
  double subTotal = 500,
  String? receiptType = 'NS',
  String status = 'completed',
  double? refundedAmount,
}) =>
    ITransaction(
      branchId: 'b1',
      status: status,
      transactionType: 'Sale',
      paymentType: 'CASH',
      cashReceived: subTotal,
      customerChangeDue: 0,
      updatedAt: _start,
      isIncome: true,
      isExpense: false,
      agentId: 'agent-test',
      subTotal: subTotal,
      receiptType: receiptType,
      refundedAmount: refundedAmount,
    );

TransactionItem _item(String txId, String name, num qty, num total) =>
    TransactionItem(
      name: name,
      transactionId: txId,
      qty: qty,
      price: total / qty,
      totAmt: total,
      discount: 0,
      prc: total / qty,
      ttCatCd: null,
    );

/// A server briefing as the connector sends it: English wire values.
FloDailyBriefing _remote(String revenue,
        {String units = '30', String? body, bool empty = false}) =>
    FloDailyBriefing.fromJson({
      'date_label': '22 Dec',
      'headline': 'Sales are coming in today.',
      'body_html': body ??
          'Revenue reached <b>RWF $revenue</b> across <b>12 transactions</b> so far today.',
      'stats': [
        {'label': 'Revenue', 'unit': 'RWF', 'value': revenue},
        {'label': 'Net profit', 'unit': 'RWF', 'value': '—'},
        {'label': 'Units sold', 'value': units},
      ],
      'empty': empty,
    });

FloDailyBriefing _local(double revenue, {int sales = 2, bool empty = false}) =>
    FloDailyBriefing(
      dateLabel: '22 Dec',
      headline: '',
      bodyHtml: '',
      stats: const [],
      empty: empty,
      day: FloSalesDay(
        branchId: 'b1',
        date: _start,
        revenue: revenue,
        sales: sales,
        units: 3,
        products: const [(name: 'Tea', price: 2500.0)],
      ),
    );

void main() {
  group('merge', () {
    test('no server briefing, or an empty one, keeps local', () {
      final local = _local(5000);
      expect(FloLocalBriefingService.merge(null, local), same(local));
      expect(
        FloLocalBriefingService.merge(_remote('0', empty: true), local),
        same(local),
      );
    });

    test('local without a numeric day yields to the server', () {
      final remote = _remote('300,000');
      expect(FloLocalBriefingService.merge(remote, null), same(remote));
      const noDay = FloDailyBriefing(
          dateLabel: '', headline: '', bodyHtml: '', stats: []);
      expect(FloLocalBriefingService.merge(remote, noDay), same(remote));
    });

    test('local at or above the server total wins', () {
      final local = _local(300000);
      expect(
        FloLocalBriefingService.merge(_remote('300,000'), local),
        same(local),
      );
    });

    test('a first local sale never replaces a higher branch total', () {
      final merged =
          FloLocalBriefingService.merge(_remote('300,000'), _local(5000))!;
      expect(merged.headline, 'Sales are coming in today.');
      final day = merged.day!;
      expect(day.revenue, 300000);
      expect(day.sales, 12);
      expect(day.units, 30);
      expect(day.branchId, 'b1');
      expect(day.date, _start);
      // The planner keeps this device's selling prices.
      expect(day.products.single.name, 'Tea');
    });

    test('an empty local day takes the server total with its numbers', () {
      final merged = FloLocalBriefingService.merge(
          _remote('300,000'), _local(0, sales: 0, empty: true))!;
      expect(merged.empty, isFalse);
      expect(merged.day!.revenue, 300000);
      expect(merged.day!.sales, 12);
    });

    test('a refund on this till never replaces a higher branch total', () {
      // This device reads only its own agent's sales: 5,000 sold, 100
      // returned. The server's 300,000 already counts the return.
      final merged =
          FloLocalBriefingService.merge(_remote('300,000'), _local(4900))!;
      expect(merged.day!.revenue, 300000);
    });

    test('a server body without a count keeps the local count', () {
      final merged = FloLocalBriefingService.merge(
          _remote('1,000', body: 'Quiet day.'), _local(500, sales: 4))!;
      expect(merged.day!.sales, 4);
      expect(merged.day!.revenue, 1000);
    });

    test('a negative server total stays negative over an empty local day', () {
      final local = _local(0, sales: 0, empty: true);
      for (final loss in ['\u22125,000', '-5,000']) {
        final merged = FloLocalBriefingService.merge(_remote(loss), local)!;
        expect(merged.day!.revenue, -5000);
      }
      // A local day with sales above the loss is newer than the server.
      final sold = _local(1000, sales: 1);
      expect(
          FloLocalBriefingService.merge(_remote('-5,000'), sold), same(sold));
    });

    test('a single transaction parses too', () {
      final merged = FloLocalBriefingService.merge(
          _remote('9,000',
              body: 'Revenue reached <b>RWF 9,000</b> across '
                  '<b>1 transaction</b> so far today.'),
          _local(0, sales: 0))!;
      expect(merged.day!.sales, 1);
    });
  });

  group('device data', () {
    final strategy = MockSyncStrategy();
    late _MockCapella capella;
    late List<ITransaction> rows;
    late List<TransactionItem> items;

    setUpAll(() {
      if (getIt.isRegistered<SyncStrategy>(instanceName: 'strategy')) {
        getIt.unregister<SyncStrategy>(instanceName: 'strategy');
      }
      getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    });

    setUp(() {
      rows = [];
      items = [];
      capella = _MockCapella();
      when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);
      when(
        () => capella.transactionsStream(
          startDate: any(named: 'startDate'),
          endDate: any(named: 'endDate'),
          branchId: any(named: 'branchId'),
          skipOriginalTransactionCheck:
              any(named: 'skipOriginalTransactionCheck'),
          removeAdjustmentTransactions:
              any(named: 'removeAdjustmentTransactions'),
          forceRealData: any(named: 'forceRealData'),
        ),
      ).thenAnswer((_) => Stream.value(rows));
      when(
        () => capella.fetchTransactionItemsReportScope(
          startDate: any(named: 'startDate'),
          endDate: any(named: 'endDate'),
          branchId: any(named: 'branchId'),
        ),
      ).thenAnswer((_) async => items);
    });

    test('an empty day is a zero day, not null', () async {
      final briefing = await FloLocalBriefingService.buildFromTransactions(
          [_txn(receiptType: 'CS')], 'b1', _start, _end);
      expect(briefing!.empty, isTrue);
      expect(briefing.day!.revenue, 0);
      expect(briefing.day!.sales, 0);
      expect(briefing.day!.date, _start);
      verifyNever(() => capella.fetchTransactionItemsReportScope(
            startDate: any(named: 'startDate'),
            endDate: any(named: 'endDate'),
            branchId: any(named: 'branchId'),
          ));
    });

    test('a day whose only sale was refunded whole is empty', () async {
      final briefing = await FloLocalBriefingService.buildFromTransactions(
          [_txn(status: 'refunded')], 'b1', _start, _end);
      expect(briefing!.empty, isTrue);
      expect(briefing.day!.revenue, 0);
    });

    test('a day with sales carries numbers and mix', () async {
      final sale = _txn(subTotal: 3000);
      final partly = _txn(
          subTotal: 2000, status: 'partially_refunded', refundedAmount: 500);
      items = [
        _item(sale.id, 'Tea', 2, 3000),
        _item(partly.id, 'Bread', 1, 2000),
      ];
      final briefing = await FloLocalBriefingService.buildFromTransactions(
          [sale, partly], 'b1', _start, _end);
      expect(briefing!.empty, isFalse);
      final day = briefing.day!;
      expect(day.revenue, 4500);
      expect(day.sales, 2);
      expect(day.units, 3);
      expect(day.products.map((p) => p.name), ['Tea', 'Bread']);
      expect(briefing.stats.first.value, '4,500');
      expect(briefing.stats.last.value, '3');
    });

    test('deviceSalesContext signs returns and caps items after summing',
        () async {
      final sale = _txn(subTotal: 100000);
      final swap = _txn(subTotal: 1000, receiptType: 'NR')..exchangeId = 'swap';
      rows = [sale, swap];
      items = [
        for (var i = 0; i < 14; i++) _item(sale.id, 'Item $i', 14 - i, 1000),
        // A second line of the same product is summed before the cap.
        _item(sale.id, 'Item 13', 5, 5000),
        _item(swap.id, 'Item 0', 1, 1000),
      ];
      final context = (await FloLocalBriefingService.deviceSalesContext(
          'b1', SalesPeriod(_start, _end, 'today')))!;
      expect(context['total_revenue'], 99000);
      expect(context['transaction_count'], 1);
      final top = context['top_items'] as List;
      expect(top, hasLength(12));
      // Item 0: 14 sold, 1 returned.
      expect(
          top, anyElement(equals({'name': 'Item 0', 'qty': 13, 'revenue': 0})));
      // Item 13 (1 + 5) ranks above items with 2 to 5 units.
      expect(top.map((e) => (e as Map)['name']), contains('Item 13'));
      // Units count every item, including those past the cap.
      expect(context['units_sold'], 14 * 15 / 2 - 1 + 5);
    });

    test('deviceSalesContext with no sales says zero', () async {
      final context = (await FloLocalBriefingService.deviceSalesContext(
          'b1', SalesPeriod(_start, _end, 'today')))!;
      expect(context['transaction_count'], 0);
      expect(context['top_items'], isEmpty);
    });
  });

  test('a chat reply keeps the model and its thinking steps', () {
    final reply = FloChatResponse.fromJson({
      'blocks': [
        {'type': 'text', 'text': 'Hi'},
        'not a block',
      ],
      'model_used': 'flo',
      'thinking': ['Read today', 3],
    });
    expect(reply.blocks, [
      {'type': 'text', 'text': 'Hi'}
    ]);
    expect(reply.modelUsed, 'flo');
    expect(reply.thinking, ['Read today', '3']);
    expect(FloChatResponse.fromJson(const {}).thinking, isEmpty);
  });
}
