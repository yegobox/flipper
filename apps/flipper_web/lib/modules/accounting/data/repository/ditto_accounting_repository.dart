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

  @override
  Future<List<Map<String, dynamic>>> fetchTransactions({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final store = _store;
    if (store == null) return [];

    final args = <String, dynamic>{
      'branchId': branchId,
      'completed': accountingSaleStatusCompleted,
      'parked': accountingSaleStatusParked,
    };

    var query =
        'SELECT * FROM transactions '
        'WHERE (branchId = :branchId OR branch_id = :branchId) '
        'AND (status = :completed OR status = :parked) '
        'AND (subTotal > 0 OR sub_total > 0)';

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

    query += ' ORDER BY createdAt DESC';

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

  @override
  Stream<List<Map<String, dynamic>>> watchTransactions({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    bool openBalancesOnly = false,
  }) {
    final store = _store;
    if (store == null) return const Stream.empty();

    final args = <String, dynamic>{
      'branchId': branchId,
      'completed': accountingSaleStatusCompleted,
      'parked': accountingSaleStatusParked,
    };
    var query =
        'SELECT * FROM transactions '
        'WHERE (branchId = :branchId OR branch_id = :branchId) '
        'AND (status = :completed OR status = :parked) '
        'AND (subTotal > 0 OR sub_total > 0)';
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
    query += ' ORDER BY createdAt DESC';

    return coalescedRows(
      perfLabel: openBalancesOnly
          ? 'books.transactions_open_refresh'
          : startDate == null && endDate == null
          ? 'books.transactions_all_refresh'
          : 'books.transactions_refresh',
      read: () async => dittoRowsOffUi(
        await store.execute(query, arguments: args),
        // Dropped where the rows are parsed, so a long history of settled
        // sales is never copied back to the UI isolate.
        keep: openBalancesOnly ? isOpenAccountingBalance : null,
      ),
      // One feed for the branch, whatever the period: the period stream,
      // the all-history stream and every period picked later share a single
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
