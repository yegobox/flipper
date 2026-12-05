import 'dart:async';

import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show
        SupabaseClient,
        SupabaseQueryBuilder,
        SupabaseStreamEvent,
        SupabaseStreamFilterBuilder;
import '../../../../helpers/fake_accounting_repository.dart';

// ---------------------------------------------------------------------------
// Mocks for Supabase client chain
// ---------------------------------------------------------------------------

class _MockSupabaseClient extends Mock implements SupabaseClient {}

/// `transactions` as Supabase's realtime stream would emit them, once.
class _RowsStream extends Stream<SupabaseStreamEvent>
    implements SupabaseStreamFilterBuilder {
  _RowsStream(this.rows);
  final SupabaseStreamEvent rows;
  final filters = <String, Object>{};

  @override
  SupabaseStreamFilterBuilder eq(String column, Object value) {
    filters[column] = value;
    return this;
  }

  @override
  StreamSubscription<SupabaseStreamEvent> listen(
    void Function(SupabaseStreamEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(rows).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQueryBuilder extends Fake implements SupabaseQueryBuilder {
  _FakeQueryBuilder(this.rowsStream);
  final _RowsStream rowsStream;

  @override
  SupabaseStreamFilterBuilder stream({
    required List<String> primaryKey,
    bool private = false,
  }) => rowsStream;
}

class _FakeStreamClient extends Fake implements SupabaseClient {
  _FakeStreamClient(this.builder);
  final _FakeQueryBuilder builder;
  final tables = <String>[];

  @override
  SupabaseQueryBuilder from(String table) {
    tables.add(table);
    return builder;
  }
}
// ---------------------------------------------------------------------------
// SupabaseAccountingRepository tests
// ---------------------------------------------------------------------------

void main() {
  group('SupabaseAccountingRepository', () {
    late _MockSupabaseClient client;
    late SupabaseAccountingRepository repo;

    setUp(() {
      client = _MockSupabaseClient();
      repo = SupabaseAccountingRepository(client);
    });

    test(
      'fetchTransactionItems returns empty list without querying when ids is empty',
      () async {
        // No mock setup needed — should short-circuit
        final result = await repo.fetchTransactionItems(transactionIds: []);
        expect(result, isEmpty);
        // SupabaseClient.from was never called
        verifyNever(() => client.from(any()));
      },
    );

    group('watchTransactions', () {
      final settledSale = {
        'id': 'sale',
        'status': 'completed',
        'sub_total': 1000,
      };
      final openLoan = {
        'id': 'loan',
        'status': 'completed',
        'sub_total': 2000,
        'is_loan': true,
        'remaining_balance': 500,
      };
      final openBill = {
        'id': 'bill',
        'status': 'completed',
        'sub_total': 3000,
        'is_expense': true,
        'remaining_balance': 3000,
      };
      final parkedCart = {'id': 'cart', 'status': 'parked', 'sub_total': 400};

      _FakeStreamClient clientFor(SupabaseStreamEvent rows) =>
          _FakeStreamClient(_FakeQueryBuilder(_RowsStream(rows)));

      test('streams the branch\'s recognized transactions', () async {
        final fake = clientFor([settledSale, openLoan, openBill, parkedCart]);
        final rows = await SupabaseAccountingRepository(
          fake,
        ).watchTransactions(branchId: 'branch-1').first;

        expect(fake.tables, ['transactions']);
        expect(fake.builder.rowsStream.filters, {'branch_id': 'branch-1'});
        expect(rows.map((r) => r['id']), ['sale', 'loan', 'bill']);
      });

      test('openBalancesOnly keeps only what is still owed', () async {
        final fake = clientFor([settledSale, openLoan, openBill, parkedCart]);
        final rows = await SupabaseAccountingRepository(
          fake,
        ).watchTransactions(branchId: 'branch-1', openBalancesOnly: true).first;

        expect(rows.map((r) => r['id']), ['loan', 'bill']);
      });
    });
  });

  // -------------------------------------------------------------------------
  // FakeAccountingRepository (used by provider tests)
  // -------------------------------------------------------------------------

  group('FakeAccountingRepository', () {
    final sampleTxns = [
      {
        'id': 'txn-1',
        'status': 'completed',
        'sub_total': 100000,
        'tax_amount': 0,
        'payment_type': 'CASH',
        'is_expense': false,
        'created_at': '2026-05-01T00:00:00Z',
      },
    ];
    final sampleItems = [
      {'transaction_id': 'txn-1', 'sply_amt': 60000},
    ];

    test('fetchTransactions returns injected list', () async {
      final repo = FakeAccountingRepository(transactions: sampleTxns);
      final result = await repo.fetchTransactions(branchId: 'branch-1');
      expect(result, sampleTxns);
    });

    test('fetchTransactionItems returns injected items', () async {
      final repo = FakeAccountingRepository(items: sampleItems);
      final result = await repo.fetchTransactionItems(
        transactionIds: ['txn-1'],
      );
      expect(result, sampleItems);
    });

    test('watchTransactions emits a single event with injected list', () async {
      final repo = FakeAccountingRepository(transactions: sampleTxns);
      final emitted = await repo.watchTransactions(branchId: 'branch-1').first;
      expect(emitted, sampleTxns);
    });

    test(
      'fetchTransactionItems with empty ids skips real query (empty repo)',
      () async {
        final repo = FakeAccountingRepository();
        final result = await repo.fetchTransactionItems(transactionIds: []);
        expect(result, isEmpty);
      },
    );
  });

  // -------------------------------------------------------------------------
  // DittoAccountingRepository: tested via FakeAccountingRepository contract
  // (Ditto SDK requires native libs — integration-tested separately).
  // -------------------------------------------------------------------------
}
