import 'dart:convert';

import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_repository.dart';
import 'package:flipper_web/services/ditto_mixins/accounting_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_core_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_rows_off_ui.dart';
import 'package:flipper_web/services/ditto_mixins/shared_change_feeds.dart';
import 'package:flutter_test/flutter_test.dart';

// Ditto's Store is a final class; the repository takes it as `dynamic`.

class _Item {
  _Item(this.value);
  final Map<String, dynamic> value;
  String get jsonString => jsonEncode(value);
}

class _Result {
  _Result(this.items);
  final List<_Item> items;
}

class _Observer {
  var cancelled = false;
  Future<void> cancel() async => cancelled = true;
}

class _Store {
  final executed = <(String, Map<String, dynamic>)>[];
  final observed = <(String, Map<String, dynamic>)>[];
  var rows = <Map<String, dynamic>>[];
  void Function(dynamic)? onChange;
  _Observer? observer;

  Future<_Result> execute(
    String dql, {
    Map<String, dynamic> arguments = const {},
  }) async {
    executed.add((dql, arguments));
    // Rows stand in already sorted; LIMIT and OFFSET apply as Ditto would.
    final limit = RegExp(r' LIMIT (\d+)').firstMatch(dql)?.group(1);
    final offset = RegExp(r' OFFSET (\d+)').firstMatch(dql)?.group(1);
    final page = rows
        .skip(offset == null ? 0 : int.parse(offset))
        .take(limit == null ? rows.length : int.parse(limit));
    return _Result([for (final r in page) _Item(r)]);
  }

  _Observer registerObserver(
    String query, {
    Map<String, dynamic> arguments = const {},
    void Function(dynamic)? onChange,
  }) {
    observed.add((query, arguments));
    this.onChange = onChange;
    return observer = _Observer();
  }
}

/// The change feed over the same fake store.
class _Service extends DittoCore with AccountingMixin {
  _Service(this.fake);
  final _Store? fake;
  @override
  dynamic get changeFeedStore => fake;
  // Feeds let go at once, so a cancel can be checked straight after.
  final _feeds = SharedChangeFeeds(linger: Duration.zero);
  @override
  SharedChangeFeeds get changeFeeds => _feeds;
}

void main() {
  late _Store store;
  late DittoAccountingRepository repo;

  setUp(() {
    store = _Store()
      ..rows = [
        {'_id': 't1', 'subTotal': 100},
      ];
    repo = DittoAccountingRepository(_Service(store), store: () => store);
  });

  test('with no Ditto, reads return nothing', () async {
    final none = DittoAccountingRepository(_Service(null));
    expect(await none.fetchTransactions(branchId: 'b'), isEmpty);
    expect(
      await none.fetchTransactionItems(transactionIds: const ['t1']),
      isEmpty,
    );
    expect(await none.watchTransactions(branchId: 'b').toList(), isEmpty);
    expect(await repo.fetchTransactionItems(transactionIds: const []), isEmpty);
  });

  test('a period read ends at the last millisecond of its end day', () async {
    final rows = await repo.fetchTransactions(
      branchId: 'b',
      startDate: DateTime(2026, 11, 1),
      endDate: DateTime(2026, 11, 30, 9),
    );
    expect(rows.single['_id'], 't1');
    final (dql, args) = store.executed.single;
    expect(dql, contains('createdAt >= :start'));
    expect(dql, contains('createdAt <= :end'));
    expect(
      args['end'],
      DateTime(2026, 11, 30, 23, 59, 59, 999).toIso8601String(),
    );
  });

  test('items are read for every transaction id in one query', () async {
    await repo.fetchTransactionItems(transactionIds: const ['a', 'b']);
    final (dql, args) = store.executed.single;
    expect(dql, contains('transactionId IN (:id0, :id1)'));
    expect(args, {'id0': 'a', 'id1': 'b'});
  });

  test('watching reads once, then once per burst of changes', () async {
    final emitted = <List<Map<String, dynamic>>>[];
    final sub = repo
        .watchTransactions(
          branchId: 'b',
          startDate: DateTime(2026, 11, 1),
          endDate: DateTime(2026, 11, 30),
        )
        .listen(emitted.add);
    await pumpEventQueue();
    expect(emitted, hasLength(1));
    expect(store.executed.single.$1, contains('createdAt <= :end'));

    // A till completing sales: the observer only marks the rows stale.
    for (var i = 0; i < 5; i++) {
      store.onChange!(null);
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(emitted, hasLength(2));
    expect(store.executed, hasLength(2));

    await sub.cancel();
    await pumpEventQueue();
    expect(store.observer!.cancelled, isTrue);
  });

  test('the period and every-transaction streams share one change feed, '
      'which watches the whole branch unsorted', () async {
    final period = repo
        .watchTransactions(
          branchId: 'b',
          startDate: DateTime(2026, 11, 1),
          endDate: DateTime(2026, 11, 30),
        )
        .listen((_) {});
    final all = repo.watchTransactions(branchId: 'b').listen((_) {});
    // The cashier picks another period: still the same feed.
    final october = repo
        .watchTransactions(
          branchId: 'b',
          startDate: DateTime(2026, 10, 1),
          endDate: DateTime(2026, 10, 31),
        )
        .listen((_) {});
    await pumpEventQueue();

    final (query, args) = store.observed.single;
    expect(query, DittoAccountingRepository.branchSalesChangeQuery);
    expect(query, isNot(contains('ORDER BY')));
    expect(query, isNot(contains(':start')));
    expect(args['branchId'], 'b');
    await period.cancel();
    await all.cancel();
    await october.cancel();
  });

  test('a large read is parsed off the UI isolate', () async {
    store.rows = [
      for (var i = 0; i < kOffUiDecodeMinRows; i++) {'_id': 't$i'},
    ];
    final rows = await repo.fetchTransactions(branchId: 'b');
    expect(rows, hasLength(kOffUiDecodeMinRows));
    expect(rows.last['_id'], 't${kOffUiDecodeMinRows - 1}');
  });

  test(
    'open-balance watch keeps only what is still owed, big or small',
    () async {
      Map<String, dynamic> row(int i, {required int owed}) => {
        '_id': 't$i',
        'status': 'completed',
        'subTotal': 100,
        'isLoan': true,
        'remainingBalance': owed,
      };
      for (final n in [3, kOffUiDecodeMinRows + 5]) {
        store.rows = [
          for (var i = 0; i < n; i++) row(i, owed: i == 1 ? 40 : 0),
        ];
        final emitted = <List<Map<String, dynamic>>>[];
        final sub = repo
            .watchTransactions(branchId: 'b', openBalancesOnly: true)
            .listen(emitted.add);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(emitted.first.map((r) => r['_id']), ['t1'], reason: 'n=$n');
        expect(store.executed.last.$1, contains('remainingBalance > 0'));
        await sub.cancel();
      }
    },
  );

  test('watching every transaction reads with no date filter, but only '
      'the newest page', () async {
    store.rows = [
      for (var i = 0; i < DittoAccountingRepository.allHistoryPageSize + 7; i++)
        {'_id': 't$i'},
    ];
    final emitted = <List<Map<String, dynamic>>>[];
    final sub = repo.watchTransactions(branchId: 'b').listen(emitted.add);
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final dql = store.executed.single.$1;
    expect(dql, isNot(contains(':start')));
    expect(dql, isNot(contains(':end')));
    expect(
      dql,
      endsWith(
        'ORDER BY createdAt DESC '
        'LIMIT ${DittoAccountingRepository.allHistoryPageSize}',
      ),
    );
    expect(
      emitted.single,
      hasLength(DittoAccountingRepository.allHistoryPageSize),
    );
    await sub.cancel();
  });

  group('every Books read is bounded', () {
    test('a period by its dates, an open-balance read by what is owed, '
        'anything else by a page', () {
      final period = DittoAccountingRepository.salesQuery(
        branchId: 'b',
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 31),
      ).query;
      expect(period, contains('createdAt >= :start'));
      expect(period, isNot(contains('LIMIT')));

      final open = DittoAccountingRepository.salesQuery(
        branchId: 'b',
        openBalancesOnly: true,
      ).query;
      expect(open, contains('(remainingBalance > 0 OR remaining_balance > 0)'));
      expect(
        open,
        contains(
          '(isLoan = true OR is_loan = true '
          'OR isExpense = true OR is_expense = true)',
        ),
      );
      expect(open, isNot(contains('LIMIT')));

      for (final all in [
        DittoAccountingRepository.salesQuery(branchId: 'b').query,
        DittoAccountingRepository.salesQuery(
          branchId: 'b',
          startDate: null,
          endDate: null,
        ).query,
      ]) {
        expect(
          all,
          endsWith('LIMIT ${DittoAccountingRepository.allHistoryPageSize}'),
        );
      }
    });

    test('an explicit page applies to any read', () {
      final q = DittoAccountingRepository.salesQuery(
        branchId: 'b',
        startDate: DateTime(2026, 12, 1),
        limit: 20,
        offset: 40,
      ).query;
      expect(q, endsWith('ORDER BY createdAt DESC LIMIT 20 OFFSET 40'));
    });

    test('the open-balance and period reads keep the branch filter '
        'and the shared status rules', () {
      final (:query, :args) = DittoAccountingRepository.salesQuery(
        branchId: 'b',
        openBalancesOnly: true,
      );
      expect(
        query,
        startsWith(
          'SELECT * FROM transactions '
          'WHERE (branchId = :branchId OR branch_id = :branchId) '
          'AND (status = :completed OR status = :parked) '
          'AND (subTotal > 0 OR sub_total > 0)',
        ),
      );
      expect(args, {
        'branchId': 'b',
        'completed': 'completed',
        'parked': 'parked',
      });
    });
  });

  test('history loads page by page, newest first, each row once', () async {
    const n = 2 * DittoAccountingRepository.allHistoryPageSize + 33;
    store.rows = [
      for (var i = 0; i < n; i++) {'_id': 't$i'},
    ];
    final seen = <String>[];
    var pages = 0;
    while (true) {
      final page = await repo.fetchTransactions(
        branchId: 'b',
        offset: seen.length,
      );
      pages++;
      seen.addAll([for (final r in page) r['_id'] as String]);
      if (page.length < DittoAccountingRepository.allHistoryPageSize) break;
    }
    expect(pages, 3);
    expect(seen, [for (var i = 0; i < n; i++) 't$i']);
    expect(store.executed.map((e) => e.$1), [
      endsWith('LIMIT ${DittoAccountingRepository.allHistoryPageSize}'),
      endsWith(
        'LIMIT ${DittoAccountingRepository.allHistoryPageSize} '
        'OFFSET ${DittoAccountingRepository.allHistoryPageSize}',
      ),
      endsWith(
        'LIMIT ${DittoAccountingRepository.allHistoryPageSize} '
        'OFFSET ${2 * DittoAccountingRepository.allHistoryPageSize}',
      ),
    ]);
  });

  test('a smaller page can be asked for', () async {
    store.rows = [
      for (var i = 0; i < 10; i++) {'_id': 't$i'},
    ];
    final page = await repo.fetchTransactions(
      branchId: 'b',
      limit: 3,
      offset: 6,
    );
    expect(page.map((r) => r['_id']), ['t6', 't7', 't8']);
  });

  group('watchCollection', () {
    test('reads once, then re-reads (coalesced) after a change', () async {
      final service = _Service(store);
      final emitted = <List<Map<String, dynamic>>>[];
      final sub = service
          .watchCollection('transactions', 'SELECT * FROM transactions', {
            'branchId': 'b',
          })
          .listen(emitted.add);
      await pumpEventQueue();
      expect(emitted.first.single['_id'], 't1');
      expect(store.executed.first.$2, {'branchId': 'b'});

      // The observer's items are never decoded: a change only wakes a read.
      store.rows = [
        {'_id': 't2'},
      ];
      store.onChange!(_Result(const []));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(emitted.last.single['_id'], 't2');

      await sub.cancel();
      await pumpEventQueue(); // the shared feed lets go on a zero timer
      expect(store.observer!.cancelled, isTrue);
      // A late change after cancel is dropped.
      final count = emitted.length;
      store.onChange?.call(_Result(const []));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(emitted, hasLength(count));
    });

    test('two streams over one query share one observer', () async {
      final service = _Service(store);
      const q = 'SELECT * FROM transactions';
      final a = service.watchCollection('transactions', q, {}).listen((_) {});
      final b = service.watchCollection('transactions', q, {}).listen((_) {});
      await pumpEventQueue();
      expect(store.observed, hasLength(1));
      await a.cancel();
      await b.cancel();
    });

    test('no Ditto: one empty list', () async {
      expect(
        await _Service(
          null,
        ).watchCollection('transactions', 'SELECT * FROM t', {}).toList(),
        [isEmpty],
      );
    });
  });
}
