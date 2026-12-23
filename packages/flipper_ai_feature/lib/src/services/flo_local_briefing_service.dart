import 'package:flipper_models/helpers/transaction_report_payment_totals.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/sync/capella/capella_sync.dart';
import 'package:flipper_services/proxy.dart';
import 'package:intl/intl.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';

import '../models/flo_models.dart';

/// Builds today's briefing from on-device Capella/Ditto sales (instant after checkout).
class FloLocalBriefingService {
  static Stream<FloDailyBriefing?> watchToday(String branchId) {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final end = start.add(const Duration(days: 1));
    final capella = ProxyService.getStrategy(Strategy.capella) as CapellaSync;

    return capella
        .transactionsStream(
          startDate: start,
          endDate: end,
          branchId: branchId,
          skipOriginalTransactionCheck: true,
          removeAdjustmentTransactions: true,
          forceRealData: true,
        )
        .asyncMap(
          (transactions) =>
              buildFromTransactions(transactions, branchId, start, end),
        );
  }

  /// Whether [tx] counts towards Flo's sales/revenue. Cash Book movements are
  /// not sales: a Cash Out (incl. a confirmed SMS debit or a purchase mirror)
  /// is `isExpense`, and a Cash In is stamped `receiptType = 'Cash In'`. Same
  /// rule as the connector's `transaction_is_flutter_export_sale`.
  static bool isFloSale(ITransaction tx) {
    if ((tx.subTotal ?? 0) <= 0) return false;
    if (tx.isExpense == true) return false;
    final receipt = tx.receiptType?.trim();
    return receipt != 'Cash In' &&
        receipt != 'Cash Out' &&
        reportTotalsSign(tx) != 0;
  }

  static double netSales(Iterable<ITransaction> rows) =>
      rows.where(isFloSale).fold<double>(0,
          (sum, tx) => sum + reportTotalsSign(tx) * reportCountedSubTotal(tx));

  static Future<FloDailyBriefing?> buildFromTransactions(
    List<ITransaction> transactions,
    String branchId,
    DateTime start,
    DateTime end,
  ) async {
    final sales = transactions.where(isFloSale).toList();
    final moneyBack =
        transactions.any((tx) => isMoneyBackRow(tx) || isRefundedSale(tx));
    if (sales.isEmpty) {
      return FloDailyBriefing(
        day: FloSalesDay(
            branchId: branchId,
            date: start,
            revenue: 0,
            sales: 0,
            units: 0,
            moneyBack: moneyBack),
        dateLabel: DateFormat('d MMM').format(start),
        headline: '',
        bodyHtml: '',
        stats: const [],
        empty: true,
      );
    }

    final revenue = netSales(sales);
    final capella = ProxyService.getStrategy(Strategy.capella) as CapellaSync;
    final items = await capella.fetchTransactionItemsReportScope(
      startDate: start,
      endDate: end,
      branchId: branchId,
    );
    final (units, products) = salesMix(sales, items);
    final unitCount = NumberFormat("#,##0.###").format(units);

    final now = DateTime.now();
    final dateLabel = DateFormat('d MMM').format(now);
    final txCount = sales.where((tx) => reportTotalsSign(tx) > 0).length;
    final l10n = FlipperL10n.current;
    final txLabel = l10n.floBriefingTransactions(txCount);
    final rev = _formatRwf(revenue);

    return FloDailyBriefing(
      day: FloSalesDay(
          branchId: branchId,
          date: start,
          revenue: revenue,
          sales: txCount,
          units: units,
          products: products,
          moneyBack: moneyBack),
      dateLabel: dateLabel,
      headline: l10n.floBriefingSalesComingIn,
      bodyHtml: l10n.floBriefingBody(rev, txLabel, unitCount),
      stats: [
        FloBriefingStat(label: l10n.floStatRevenue, unit: 'RWF', value: rev),
        FloBriefingStat(label: l10n.floStatNetProfit, unit: 'RWF', value: '—'),
        FloBriefingStat(label: l10n.floStatUnitsSold, value: unitCount),
      ],
      empty: false,
    );
  }

  static (double, List<({String name, double price})>) salesMix(
    List<ITransaction> sales,
    List<TransactionItem> items,
  ) {
    final signs = {
      for (final tx in sales)
        tx.id.replaceAll("-", "").toLowerCase(): reportTotalsSign(tx)
    };
    final totals = <String, ({double qty, double revenue})>{};
    var units = 0.0;
    for (final item in items) {
      if (item.active == false) continue;
      final sign = _itemSign(item, signs);
      final qty = item.qty.toDouble();
      units += qty * sign;
      final name = item.name.trim();
      // A return reverses units but does not establish a selling price.
      if (sign <= 0 || qty <= 0 || name.isEmpty) continue;
      final amount = item.totAmt?.toDouble() ?? item.price.toDouble() * qty;
      if (!amount.isFinite || amount <= 0) continue;
      final before = totals[name] ?? (qty: 0.0, revenue: 0.0);
      totals[name] = (qty: before.qty + qty, revenue: before.revenue + amount);
    }
    final ranked = totals.entries.toList()
      ..sort((a, b) => b.value.qty.compareTo(a.value.qty));
    return (
      units,
      [
        for (final e in ranked.take(5))
          (name: e.key, price: e.value.revenue / e.value.qty)
      ]
    );
  }

  static int _itemSign(TransactionItem item, Map<String, int> signs) =>
      signs[item.transactionId?.trim().replaceAll('-', '').toLowerCase()] ?? 0;

  static Future<Map<String, dynamic>?> todayDeviceSalesContext(
    String branchId,
  ) =>
      deviceSalesContext(branchId, SalesPeriod.today());

  /// On-device sales context for an arbitrary [period] (today, yesterday, this
  /// week, …). Returns aggregates + a per-item breakdown. Returns a zeroed
  /// context (not null) when there were simply no sales in the window, so the
  /// model can say "no sales <period>" instead of guessing; returns null only
  /// when the data could not be loaded.
  static Future<Map<String, dynamic>?> deviceSalesContext(
    String branchId,
    SalesPeriod period,
  ) async {
    final start = period.start;
    final end = period.end;
    final capella = ProxyService.getStrategy(Strategy.capella) as CapellaSync;

    List<ITransaction> transactions;
    try {
      transactions = await capella
          .transactionsStream(
            startDate: start,
            endDate: end,
            branchId: branchId,
            skipOriginalTransactionCheck: true,
            removeAdjustmentTransactions: true,
            forceRealData: true,
          )
          .first
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return null;
    }

    final sales = transactions.where(isFloSale).toList();
    if (sales.isEmpty) {
      return {
        'period_label': period.label,
        'total_revenue': 0,
        'units_sold': 0,
        'transaction_count': 0,
        'top_items': const <Map<String, dynamic>>[],
        'data_source': 'device_ditto',
      };
    }

    final revenue = netSales(sales);
    // Item-level breakdown so the model answers "what sold?" from real data
    // instead of inventing product names.
    final topItems = await _topItemsSold(branchId, start, end, sales);
    final units = topItems.fold<num>(
      0,
      (s, it) => s + (it['qty'] as num? ?? 0),
    );

    return {
      'period_label': period.label,
      'total_revenue': revenue.round(),
      'units_sold': units,
      'transaction_count': sales.where((tx) => reportTotalsSign(tx) > 0).length,
      'top_items': topItems.take(12).toList(),
      'data_source': 'device_ditto',
    };
  }

  /// Aggregates today's sold items by name → [{name, qty, revenue}], sorted by
  /// quantity desc. Sum units before capping the prompt at 12. Empty when there is no item-level data.
  static Future<List<Map<String, dynamic>>> _topItemsSold(
    String branchId,
    DateTime start,
    DateTime end,
    List<ITransaction> sales,
  ) async {
    try {
      final capella = ProxyService.getStrategy(Strategy.capella) as CapellaSync;
      final items = await capella.fetchTransactionItemsReportScope(
        startDate: start,
        endDate: end,
        branchId: branchId,
      );
      final signs = {
        for (final tx in sales)
          tx.id.replaceAll("-", "").toLowerCase(): reportTotalsSign(tx)
      };
      final qtyByName = <String, double>{};
      final revByName = <String, double>{};
      for (final it in items) {
        if (it.active == false) continue;
        final sign = _itemSign(it, signs);
        if (sign == 0) continue;
        final name = it.name.trim().isEmpty ? 'Unnamed item' : it.name.trim();
        final qty = it.qty.toDouble();
        final rev = it.totAmt?.toDouble() ?? (it.price.toDouble() * qty);
        qtyByName[name] = (qtyByName[name] ?? 0) + sign * qty;
        revByName[name] = (revByName[name] ?? 0) + sign * rev;
      }
      final names = qtyByName.keys.toList()
        ..sort((a, b) => qtyByName[b]!.compareTo(qtyByName[a]!));
      return [
        for (final n in names)
          {
            'name': n,
            'qty': qtyByName[n]! % 1 == 0
                ? qtyByName[n]!.toInt()
                : double.parse(qtyByName[n]!.toStringAsFixed(2)),
            'revenue': revByName[n]!.round(),
          },
      ];
    } catch (_) {
      return const [];
    }
  }

  /// The briefing the home shows. Local wins when there is no server
  /// briefing, when it already holds at least the server's total, or when
  /// money went back today (a refund or exchange can lower the total).
  /// Otherwise the server's branch total wins (other tills sold more than
  /// this device has synced) and carries a numeric day, so the target card
  /// stays.
  static FloDailyBriefing? merge(
    FloDailyBriefing? remote,
    FloDailyBriefing? local,
  ) {
    if (remote == null || remote.empty) return local;
    final day = local?.day;
    if (day == null) return remote;
    final remoteRevenue = _parseStat(remote, 'Revenue');
    if (day.revenue >= remoteRevenue - 0.01 || day.moneyBack) return local;
    return FloDailyBriefing(
      dateLabel: remote.dateLabel,
      headline: remote.headline,
      bodyHtml: remote.bodyHtml,
      stats: remote.stats,
      day: FloSalesDay(
        branchId: day.branchId,
        date: day.date,
        revenue: remoteRevenue,
        sales: _remoteSales(remote) ?? day.sales,
        units: _parseStat(remote, 'Units sold'),
        products: day.products,
      ),
    );
  }

  /// The server's stats are English wire values ("375,000", "−5,000"), never
  /// translated text.
  static double _parseStat(FloDailyBriefing briefing, String label) {
    for (final stat in briefing.stats) {
      if (stat.label != label) continue;
      final value =
          double.tryParse(stat.value.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0;
      return stat.value.trimLeft().startsWith(RegExp('[-\u2212]'))
          ? -value
          : value;
    }
    return 0;
  }

  /// The server's sale count, from its English body ("across 15
  /// transactions"). Null when the body does not say.
  static int? _remoteSales(FloDailyBriefing briefing) {
    final match =
        RegExp(r'([0-9][0-9,]*) transactions?').firstMatch(briefing.bodyHtml);
    return match == null
        ? null
        : int.tryParse(match.group(1)!.replaceAll(',', ''));
  }

  static String _formatRwf(double value) {
    final whole = value.round();
    return NumberFormat('#,###').format(whole);
  }
}

/// A resolved date window for sales queries, with a human label for the prompt.
/// [end] is exclusive (i.e. `[start, end)`).
class SalesPeriod {
  final DateTime start;
  final DateTime end;
  final String label;
  const SalesPeriod(this.start, this.end, this.label);

  static SalesPeriod today() {
    final now = DateTime.now();
    final s = DateTime(now.year, now.month, now.day);
    return SalesPeriod(s, s.add(const Duration(days: 1)), 'today');
  }

  static SalesPeriod yesterday() {
    final now = DateTime.now();
    final s = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 1));
    return SalesPeriod(s, s.add(const Duration(days: 1)), 'yesterday');
  }

  /// Best-effort natural-language detection of the period a question is about.
  /// Defaults to today when nothing matches.
  static SalesPeriod resolve(String message) {
    final m = message.toLowerCase();
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day);
    final tomorrow = midnight.add(const Duration(days: 1));

    if (m.contains('yesterday')) return yesterday();
    if (m.contains('last month')) {
      return SalesPeriod(
        DateTime(now.year, now.month - 1, 1),
        DateTime(now.year, now.month, 1),
        'last month',
      );
    }
    if (m.contains('this month') || m.contains('month')) {
      return SalesPeriod(
        DateTime(now.year, now.month, 1),
        DateTime(now.year, now.month + 1, 1),
        'this month',
      );
    }
    if (m.contains('last 7') ||
        m.contains('past 7') ||
        m.contains('last week') ||
        m.contains('past week')) {
      return SalesPeriod(
        midnight.subtract(const Duration(days: 7)),
        tomorrow,
        'the last 7 days',
      );
    }
    if (m.contains('this week') || m.contains('week')) {
      // Week starting Monday through end of today.
      final s = midnight.subtract(Duration(days: midnight.weekday - 1));
      return SalesPeriod(s, tomorrow, 'this week');
    }
    return today();
  }
}
