import 'package:flipper_accounting/accounting_ditto_store.dart';
import 'package:flipper_accounting/fiscal_period.dart';
import 'package:flipper_accounting/fiscal_period_row_mapper.dart';
import 'package:intl/intl.dart';

/// What happens to a new entry dated in a month that was closed in Books.
enum ClosedPeriodRule {
  /// Post it on the first open day after that month, with its own date in the
  /// memo. For what the app records by itself (purchases, payroll, supplier
  /// payments, production, SMS): the money moved, so it must not be lost.
  postLater,

  /// Refuse it with a [ClosedPeriodException]. For Books, where someone is
  /// there to reopen the month.
  refuse,
}

/// A change to an entry of a closed month was refused.
class ClosedPeriodException implements Exception {
  const ClosedPeriodException(this.day);

  /// The entry's date.
  final DateTime day;

  /// The closed month, e.g. `Nov 2026`.
  String get month => DateFormat('MMM yyyy').format(day);

  @override
  String toString() =>
      '$month is closed in Books. Reopen it to change its entries.';
}

/// The months a business closed in Books.
///
/// data-connector posts the sales and follows the same rules
/// (`src/accounting/periods.rs`); keep the two in step.
class ClosedPeriods {
  const ClosedPeriods(this._closed);

  final List<FiscalPeriod> _closed;

  static const collection = 'fiscal_periods';

  static Future<ClosedPeriods> read(
    AccountingDittoStore store,
    String businessId, {
    DateTime? now,
  }) async {
    final rows = await store.queryCollection(
      collection,
      'SELECT * FROM $collection WHERE businessId = :businessId',
      {'businessId': businessId},
    );
    final today = now ?? DateTime.now();
    return ClosedPeriods([
      for (final row in rows)
        if (FiscalPeriodRowMapper.fromRow(row) case final period
            when period.blocksPostingOn(today))
          period,
    ]);
  }

  /// Throws a [ClosedPeriodException] when [day] is in a closed month.
  void check(DateTime? day) {
    if (day != null && firstOpenAfter(day) != null) {
      throw ClosedPeriodException(day);
    }
  }

  /// The first open day after the closed month(s) [day] is in; null when
  /// [day] is open.
  ///
  /// A record made at [recordedAt], before its month was closed, is part of
  /// that month: another device may have posted it there already.
  DateTime? firstOpenAfter(DateTime day, {DateTime? recordedAt}) {
    var open = DateTime(day.year, day.month, day.day);
    var moved = false;
    for (var i = 0; i < _closed.length; i++) {
      final period = _closed.where((p) => p.covers(open)).firstOrNull;
      if (period == null) break;
      if (recordedAt != null && period.tookEntriesAt(recordedAt)) break;
      final end = period.endsOn;
      open = DateTime(end.year, end.month, end.day + 1);
      moved = true;
    }
    return moved ? open : null;
  }
}
