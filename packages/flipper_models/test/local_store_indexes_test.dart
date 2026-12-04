import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/local_store_indexes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every statement is a safe, idempotent CREATE INDEX', () {
    for (final statement in localStoreIndexStatements()) {
      expect(statement, startsWith('CREATE INDEX IF NOT EXISTS '));
      expect(statement, contains(' ON '));
      expect(
        RegExp(r'\(\w+\)$').hasMatch(statement),
        isTrue,
        reason: 'one field per index — composite needs SDK 5.1.0: $statement',
      );
    }
  });

  test('covers the fields a cart write filters on', () {
    final statements = localStoreIndexStatements().join('\n');

    expect(statements, contains('ON transaction_items (transactionId)'));
    expect(statements, contains('ON transaction_items (variantId)'));
    expect(statements, contains('ON transactions (branchId)'));
    expect(statements, contains('ON transactions (status)'));
    expect(statements, contains('ON transactions (createdAt)'));
  });

  test('covers both keys Books reads a ledger by, and the line join', () {
    final statements = localStoreIndexStatements().join('\n');

    // An OR only uses indexes when every side of it has one.
    for (final c in ['journal_entries', 'journal_lines']) {
      expect(statements, contains('ON $c (businessId)'));
      expect(statements, contains('ON $c (business_id)'));
    }
    expect(statements, contains('ON journal_lines (journalEntryId)'));
  });

  test('covers what Books filters on while recording', () {
    final statements = localStoreIndexStatements().join('\n');

    // `branchId = :b OR branch_id = :b` scans every transaction otherwise.
    expect(statements, contains('ON transactions (branch_id)'));
    // Every document post looks its entry up by transaction first.
    expect(statements, contains('ON journal_entries (transactionId)'));
    expect(statements, contains('ON chart_of_accounts (businessId)'));
    expect(statements, contains('ON chart_of_accounts (business_id)'));
    for (final c in [
      'accounting_documents',
      'accounting_contacts',
      'bank_statement_lines',
      'accounting_settings',
      'accounting_audit_logs',
      'accounting_recurring_schedules',
    ]) {
      expect(statements, contains('ON $c (businessId)'));
    }
  });

  test('index names are unique per collection and field', () {
    final names = [
      for (final s in localStoreIndexStatements())
        RegExp(r'IF NOT EXISTS (\w+) ON').firstMatch(s)!.group(1)!,
    ];

    expect(names.toSet().length, names.length);
  });

  test('a collection is never indexed on the same field twice', () {
    for (final entry in kLocalStoreIndexedFields.entries) {
      expect(
        entry.value.toSet().length,
        entry.value.length,
        reason: '${entry.key} repeats a field',
      );
    }
  });

  test('the index records cover every field once, with no duplicates', () {
    final indexes = localStoreIndexes();
    final expected = [
      for (final entry in kLocalStoreIndexedFields.entries)
        for (final field in entry.value) (entry.key, field),
    ];

    expect([for (final i in indexes) (i.collection, i.field)], expected);
    expect({for (final i in indexes) i.name}.length, indexes.length);
    expect({for (final i in indexes) i.statement}.length, indexes.length);
  });

  test('each record\'s statement creates that record\'s index', () {
    for (final index in localStoreIndexes()) {
      expect(
        index.statement,
        'CREATE INDEX IF NOT EXISTS ${index.name} '
        'ON ${index.collection} (${index.field})',
      );
    }
    expect(localStoreIndexStatements(), [
      for (final index in localStoreIndexes()) index.statement,
    ]);
  });

  group('ensureLocalStoreIndexes', () {
    setUp(resetLocalStoreIndexesForTest);

    final all = localStoreIndexes();
    final total = all.length;
    List<Map<String, dynamic>> rowsFor(
      Iterable<LocalStoreIndex> indexes,
      Map<String, dynamic> Function(LocalStoreIndex) row,
    ) => [for (final i in indexes) row(i)];

    test('ignores a null store', () async {
      await ensureLocalStoreIndexes(ditto: null);
    });

    test('creates nothing when every `_id` is collection.name', () async {
      final ditto = _FakeDitto(
        rows: rowsFor(all, (i) => {'_id': '${i.collection}.${i.name}'}),
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('creates nothing when every `_id` is the bare name', () async {
      final ditto = _FakeDitto(rows: rowsFor(all, (i) => {'_id': i.name}));

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('matches on name and collection fields', () async {
      final ditto = _FakeDitto(
        rows: rowsFor(
          all,
          (i) => {
            '_id': 'opaque-${i.name}',
            'name': i.name,
            'collection': i.collection,
          },
        ),
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('matches a name field with no collection', () async {
      final ditto = _FakeDitto(rows: rowsFor(all, (i) => {'name': i.name}));

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('matches a bare `_id` beside a collection field', () async {
      final ditto = _FakeDitto(
        rows: rowsFor(all, (i) => {'_id': i.name, 'collection': i.collection}),
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('matches an `_id` that is a map of name and collection', () async {
      final ditto = _FakeDitto(
        rows: rowsFor(
          all,
          (i) => {
            '_id': {'index_name': i.name, 'collection_name': i.collection},
          },
        ),
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('a name held on another collection does not count', () async {
      final ditto = _FakeDitto(
        rows: [
          ...rowsFor(all.skip(1), (i) => {'_id': '${i.collection}.${i.name}'}),
          {'name': all.first.name, 'collection': 'somewhere_else'},
        ],
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, [all.first.statement]);
    });

    test('a partial match creates only the missing indexes', () async {
      final missing = {all.first, all[5], all.last};
      final ditto = _FakeDitto(
        rows: rowsFor(
          all.where((i) => !missing.contains(i)),
          (i) => {'_id': '${i.collection}.${i.name}'},
        ),
      );

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, [for (final i in missing) i.statement]);
    });

    test('an unknown id format creates all and logs the rows once', () async {
      final rows = [
        for (var n = 0; n < 35; n++)
          {
            '_id': 'mystery:$n',
            'fields': ['x'],
          },
      ];
      final logged = talker.history.length;

      await ensureLocalStoreIndexes(ditto: _FakeDitto(rows: rows));
      resetLocalStoreIndexesForTest();
      final ditto = _FakeDitto(rows: rows);
      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, total);
      final unknown = talker.history
          .skip(logged)
          .map((e) => e.message ?? '')
          .where((m) => m.contains('none match an expected index'))
          .toList();
      // Reset clears the once-only flag, so each pass logged it once.
      expect(unknown.length, 2);
      expect(unknown.first, contains('mystery:0'));
      expect(unknown.first, contains('mystery:29'));
      expect(unknown.first, isNot(contains('mystery:30')));
      expect(unknown.first, contains('(+5 more)'));
    });

    test('logs the unknown format only once per process', () async {
      final ditto = _FakeDitto(
        rows: [
          {'_id': 'mystery'},
        ],
        failCreates: true,
      );
      final logged = talker.history.length;

      await ensureLocalStoreIndexes(ditto: ditto);
      await ensureLocalStoreIndexes(ditto: ditto);

      final unknown = talker.history
          .skip(logged)
          .where((e) => (e.message ?? '').contains('none match'));
      expect(unknown.length, 1);
    });

    test('an empty store creates all of them', () async {
      final ditto = _FakeDitto(rows: const []);

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, total);
    });

    test('a throwing system:indexes read falls back to creating all', () async {
      final ditto = _FakeDitto(rows: null);
      final logged = talker.history.length;

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, total);
      expect(
        talker.history.skip(logged).map((e) => e.message ?? ''),
        contains(contains('cannot read system:indexes')),
      );
    });

    test(
      'falls back to plain CREATE INDEX when IF NOT EXISTS is rejected',
      () async {
        final ditto = _FakeDitto(rows: const [], rejectIfNotExists: true);

        await ensureLocalStoreIndexes(ditto: ditto);

        expect(ditto.store.creates.length, total);
        expect(
          ditto.store.creates,
          everyElement(startsWith('CREATE INDEX idx_')),
        );
      },
    );

    test('runs once per process after a clean pass', () async {
      final ditto = _FakeDitto(rows: const []);

      await ensureLocalStoreIndexes(ditto: ditto);
      await ensureLocalStoreIndexes(ditto: _FakeDitto(rows: const []));
      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, total);
      // One pass: the existence check, then the log of what it built.
      expect(ditto.store.listings, 2);
    });

    test('concurrent callers share one pass', () async {
      final ditto = _FakeDitto(rows: const []);

      await Future.wait([
        ensureLocalStoreIndexes(ditto: ditto),
        ensureLocalStoreIndexes(ditto: ditto),
      ]);

      expect(ditto.store.creates.length, total);
      // One pass: the existence check, then the log of what it built.
      expect(ditto.store.listings, 2);
    });

    test('a pass with a failed index is retried by the next caller', () async {
      final ditto = _FakeDitto(rows: const [], failCreates: true);

      await ensureLocalStoreIndexes(ditto: ditto);
      await ensureLocalStoreIndexes(ditto: ditto);

      // Two passes, each a check plus a log of the failures.
      expect(ditto.store.listings, 4);
    });

    test('a pass that throws never escapes and is retried', () async {
      // Logging this row throws, after the once-only flag is set.
      final ditto = _FakeDitto(
        rows: [
          {'_id': _ThrowingToString()},
        ],
      );

      await ensureLocalStoreIndexes(ditto: ditto);
      expect(ditto.store.creates, isEmpty);

      await ensureLocalStoreIndexes(ditto: ditto);
      expect(ditto.store.creates.length, total);
    });
  });
}

class _FakeDitto {
  _FakeDitto({
    required List<Map<String, dynamic>>? rows,
    bool rejectIfNotExists = false,
    bool failCreates = false,
  }) : store = _FakeStore(rows, rejectIfNotExists, failCreates);
  final _FakeStore store;
}

class _ThrowingToString {
  @override
  String toString() => throw StateError('unprintable');
}

class _FakeStore {
  _FakeStore(this.rows, this.rejectIfNotExists, this.failCreates);

  /// What `system:indexes` returns; null makes the read throw.
  final List<Map<String, dynamic>>? rows;
  final bool rejectIfNotExists;
  final bool failCreates;
  final List<String> creates = [];
  var listings = 0;

  Future<_Result> execute(String query) async {
    if (query.startsWith('SELECT * FROM system:indexes')) {
      listings++;
      final listed = rows;
      if (listed == null) throw StateError('system:indexes unavailable');
      return _Result([for (final row in listed) _Doc(row)]);
    }
    if (failCreates) throw StateError('cannot create');
    if (rejectIfNotExists && query.contains('IF NOT EXISTS')) {
      throw StateError('syntax error');
    }
    creates.add(query);
    return _Result(const []);
  }
}

class _Result {
  _Result(this.items);
  final List<_Doc> items;
}

class _Doc {
  _Doc(this.value);
  final Map<String, dynamic> value;
}
