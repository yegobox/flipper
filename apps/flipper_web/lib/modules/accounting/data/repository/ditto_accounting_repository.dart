import 'dart:async';

import 'package:flipper_web/modules/accounting/data/mapper/accounting_transaction_semantics.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/coalesced_rows.dart';
import 'package:flipper_web/services/ditto_mixins/accounting_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_rows_off_ui.dart';
import 'package:flutter/foundation.dart';

/// Ditto DQL implementation — swap in via the [accountingRepositoryProvider]
/// override to read from the local Ditto store instead of Supabase.
///
/// Column names here are camelCase (Ditto document convention).
/// The mapper layer accepts both camelCase and snake_case, so switching
/// backends requires no mapper changes.
class DittoAccountingRepository implements AccountingRepository {
  /// What the change feed watches: the branch's finalized sales, any date.
  /// No `ORDER BY`, as only whether something changed matters, and Ditto
  /// would otherwise sort the branch's sales again on every write.
  @visibleForTesting
  static const branchSalesChangeQuery =
      'SELECT * FROM transactions '
      'WHERE (branchId = :branchId OR branch_id = :branchId) '
      'AND (status = :completed OR status = :parked) '
      'AND (subTotal > 0 OR sub_total > 0)';

  /// Rows in one page of the branch's whole history. A read with no period
  /// returns the newest page; `offset` (in [fetchTransactions]) loads the
  /// next ones. Never the whole history in one read: on a busy till that was
  /// tens of thousands of sales, fetched on the UI isolate on every refresh.
  static const allHistoryPageSize = 500;

  /// The read behind [fetchTransactions] and [watchTransactions].
  ///
  /// A period bounds it by date. The open balances bound it in DQL to sales
  /// and expenses with money still owed (what [isOpenAccountingBalance]
  /// then checks exactly), instead of reading every settled sale to drop it
  /// in Dart. With neither, it is one page of [allHistoryPageSize] rows, or
  /// [limit] when given.
  @visibleForTesting
  static ({String query, Map<String, dynamic> args}) salesQuery({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    bool openBalancesOnly = false,
    int? limit,
    int offset = 0,
  }) {
    final args = <String, dynamic>{
      'branchId': branchId,
      'completed': accountingSaleStatusCompleted,
      'parked': accountingSaleStatusParked,
    };
    // The branch filter and its legacy snake_case twin are both indexed
    // (`kLocalStoreIndexedFields`), so the OR still reads through indexes.
    var query =
        'SELECT * FROM transactions '
        'WHERE (branchId = :branchId OR branch_id = :branchId) '
        'AND (status = :completed OR status = :parked) '
        'AND (subTotal > 0 OR sub_total > 0)';
    if (openBalancesOnly) {
      query +=
          ' AND (remainingBalance > 0 OR remaining_balance > 0)'
          ' AND (isLoan = true OR is_loan = true'
          ' OR isExpense = true OR is_expense = true)';
    }
    if (startDate != null) {
      query += ' AND (createdAt >= :start OR created_at >= :start)';
      args['start'] = startDate.toIso8601String();
    }
    if (endDate != null) {
      query += ' AND (createdAt <= :end OR created_at <= :end)';
      args['end'] = DateTime(
        endDate.year,
        endDate.month,
        endDate.day,
        23,
        59,
        59,
        999,
      ).toIso8601String();
    }
    // `_id` breaks ties: sales stamped with the same `createdAt` keep one
    // order across queries, so paging never repeats or skips one.
    query += ' ORDER BY createdAt DESC, _id DESC';

    final unbounded = startDate == null && endDate == null && !openBalancesOnly;
    final pageSize = limit ?? (unbounded ? allHistoryPageSize : null);
    if (pageSize != null) query += ' LIMIT $pageSize';
    // A period read skips [offset] rows too, and stays unlimited without a
    // [limit].
    if (offset > 0) query += ' OFFSET $offset';
    return (query: query, args: args);
  }

  const DittoAccountingRepository(
    this._dittoService, {
    @visibleForTesting dynamic Function()? store,
  }) : _storeOverride = store;

  final AccountingMixin _dittoService;
  final dynamic Function()? _storeOverride;

  /// Ditto's store, or null before Ditto is up. `dynamic` so tests can pass a
  /// fake through `store`, as Ditto's `Store` is a final class.
  dynamic get _store => _storeOverride != null
      ? _storeOverride()
      : _dittoService.dittoInstance?.store;

  /// With no period, the newest [allHistoryPageSize] rows (or [limit]);
  /// [offset] skips that many of the newest, so a history view loads the
  /// next page with `offset: rowsSoFar`.
  @override
  Future<List<Map<String, dynamic>>> fetchTransactions({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    int? limit,
    int offset = 0,
  }) async {
    final store = _store;
    if (store == null) return [];

    final (:query, :args) = salesQuery(
      branchId: branchId,
      startDate: startDate,
      endDate: endDate,
      limit: limit,
      offset: offset,
    );
    final result = await store.execute(query, arguments: args);
    return dittoRowsOffUi(result);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTransactionItems({
    required List<String> transactionIds,
  }) async {
    if (transactionIds.isEmpty) return [];

    final store = _store;
    if (store == null) return [];

    // Build positional placeholders: :id0, :id1, ...
    final placeholders = transactionIds.indexed
        .map((e) => ':id${e.$1}')
        .join(', ');
    final args = <String, dynamic>{
      for (final (i, id) in transactionIds.indexed) 'id$i': id,
    };

    final result = await store.execute(
      'SELECT * FROM transaction_items WHERE transactionId IN ($placeholders)',
      arguments: args,
    );
    return dittoRowsOffUi(result);
  }

  /// With no period and not [openBalancesOnly], the newest
  /// [allHistoryPageSize] rows: never the branch's whole history.
  @override
  Stream<List<Map<String, dynamic>>> watchTransactions({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    bool openBalancesOnly = false,
  }) {
    final store = _store;
    if (store == null) return const Stream.empty();

    final (:query, :args) = salesQuery(
      branchId: branchId,
      startDate: startDate,
      endDate: endDate,
      openBalancesOnly: openBalancesOnly,
    );

    return coalescedRows(
      perfLabel: openBalancesOnly
          ? 'books.transactions_open_refresh'
          : startDate == null && endDate == null
          ? 'books.transactions_all_refresh'
          : 'books.transactions_refresh',
      read: () async => dittoRowsOffUi(
        await store.execute(query, arguments: args),
        // The DQL already keeps only rows with a balance; this applies the
        // exact rule (recognized sale, loan or expense) where they are
        // parsed.
        keep: openBalancesOnly ? isOpenAccountingBalance : null,
      ),
      // One feed for the branch, whatever the period: the period stream,
      // the open-balance stream and every period picked later share a single
      // observer instead of registering their own on the UI thread.
      changes: () =>
          _dittoService.watchChanges('transactions', branchSalesChangeQuery, {
            'branchId': branchId,
            'completed': accountingSaleStatusCompleted,
            'parked': accountingSaleStatusParked,
          }),
    );
  }
}
