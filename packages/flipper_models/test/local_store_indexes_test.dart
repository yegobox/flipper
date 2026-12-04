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

  test('expected ids line up one-to-one with the statements', () {
    final statements = localStoreIndexStatements();
    final ids = expectedLocalStoreIndexIds().toList();

    expect(ids.length, statements.length);
    for (var i = 0; i < ids.length; i++) {
      final name = ids[i].split('.').last;
      expect(statements[i], contains('IF NOT EXISTS $name ON '));
    }
  });

  group('ensureLocalStoreIndexes', () {
    setUp(resetLocalStoreIndexesForTest);

    test('creates nothing when every index already exists', () async {
      final ditto = _FakeDitto(existing: expectedLocalStoreIndexIds());

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates, isEmpty);
    });

    test('creates only the missing indexes', () async {
      final all = expectedLocalStoreIndexIds();
      final missing = all.first;
      final ditto = _FakeDitto(existing: all.difference({missing}));

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, 1);
      expect(ditto.store.creates.single, contains(missing.split('.').last));
    });

    test('creates all of them when the store cannot be listed', () async {
      final ditto = _FakeDitto(existing: null);

      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, localStoreIndexStatements().length);
    });

    test('runs once per store', () async {
      final ditto = _FakeDitto(existing: <String>{});

      await ensureLocalStoreIndexes(ditto: ditto);
      await ensureLocalStoreIndexes(ditto: ditto);

      expect(ditto.store.creates.length, localStoreIndexStatements().length);
    });
  });
}

class _FakeDitto {
  _FakeDitto({required Set<String>? existing}) : store = _FakeStore(existing);
  final _FakeStore store;
}

class _FakeStore {
  _FakeStore(this.existing);
  final Set<String>? existing;
  final List<String> creates = [];

  Future<_Result> execute(String query) async {
    if (query.startsWith('SELECT * FROM system:indexes')) {
      final ids = existing;
      if (ids == null) throw StateError('system:indexes unavailable');
      return _Result([
        for (final id in ids) _Doc({'_id': id}),
      ]);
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
