import 'package:flipper_accounting/accounting_ledger_repository.dart';
import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/ditto_accounting_ledger_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/in_memory_accounting_store.dart';

const _biz = 'biz';

/// Takes [updates] more updates, then stops.
class _StopsStore extends InMemoryAccountingStore {
  int? updates;

  @override
  Future<void> executeUpdate(
    String collection,
    String docId,
    Map<String, dynamic> data,
  ) async {
    if (updates case final left?) {
      if (left == 0) throw StateError('down');
      updates = left - 1;
    }
    await super.executeUpdate(collection, docId, data);
  }
}

void main() {
  late _StopsStore store;
  late DittoAccountingLedgerRepository ledger;

  Future<void> post(String entryId, {String src = 'Invoice'}) =>
      ledger.createJournalEntry(
        businessId: _biz,
        entryId: entryId,
        transactionId: 'INV-7',
        entry: JournalEntry(
          id: 'JE-1',
          date: '30 Oct 2025',
          memo: 'Invoice INV-7 — Globex',
          ref: 'INV-7',
          status: JournalStatus.posted,
          src: src,
          lines: const [
            JournalLine(ac: '1100', dr: 11800),
            JournalLine(ac: '4010', cr: 10000),
            JournalLine(ac: '2100', cr: 1800),
          ],
        ),
      );

  Future<void> cancel({bool mustExist = true}) => ledger.cancelJournalEntries(
    businessId: _biz,
    transactionId: 'INV-7',
    source: 'Invoice',
    mustExist: mustExist,
  );

  Future<String?> found() => ledger.findEntryIdByTransactionId(
    businessId: _biz,
    transactionId: 'INV-7',
  );

  setUp(() async {
    store = _StopsStore();
    ledger = DittoAccountingLedgerRepository(
      store,
      closedPeriodRule: ClosedPeriodRule.refuse,
    );
    await post('e1');
  });

  test('the amounts leave the books and the number is free again', () async {
    await cancel();
    for (final account in ['1100', '4010', '2100']) {
      expect(store.creditBalance(account), 0);
    }
    final row = store.doc('journal_entries', 'e1')!;
    expect(row['memo'], 'Deleted · Invoice INV-7 — Globex');
    expect(row['entryDate'], startsWith('2025-10-30'));
    expect(row['transaction_id'], row['transactionId']);
    expect(await found(), isNull);

    // Once more finds nothing to do.
    await cancel();
    expect(store.doc('journal_entries', 'e1'), row);
  });

  test('an entry posted twice is taken out twice', () async {
    await post('e2');
    await cancel();
    expect(store.creditBalance('4010'), 0);
    expect(await found(), isNull);
  });

  test("a bill's entry under the same number stays", () async {
    await cancel();
    await post('e2', src: 'Bill');
    await cancel();
    expect(await found(), 'e2');
    expect(store.creditBalance('4010'), 10000);
  });

  void closeOctober() => store.collections['fiscal_periods'] = {
    'p': {
      '_id': 'p',
      'id': 'p',
      'businessId': _biz,
      'startsOn': '2025-10-01',
      'endsOn': '2025-10-31',
      'status': 'closed',
    },
  };

  test('a closed month refuses, and nothing changes', () async {
    closeOctober();
    await expectLater(cancel(), throwsA(isA<ClosedPeriodException>()));
    expect(await found(), 'e1');
    expect(store.creditBalance('4010'), 10000);
  });

  test('a month closed after a first try stopped refuses only while there are '
      'amounts left', () async {
    store.updates = 2; // the memo and one line
    await expectLater(cancel(), throwsStateError);
    closeOctober();
    store.updates = null;
    await expectLater(cancel(), throwsA(isA<ClosedPeriodException>()));

    store.collections.remove('fiscal_periods');
    store.updates = 4; // all but the key
    await expectLater(cancel(), throwsStateError);
    closeOctober();
    store.updates = null;
    await cancel();
    expect(await found(), isNull);
  });

  // Memo, three lines, key.
  for (var done = 0; done < 5; done++) {
    test('trying again finishes one that stopped after $done writes', () async {
      store.updates = done;
      await expectLater(cancel(), throwsStateError);
      expect(await found(), 'e1');
      store.updates = null;
      await cancel();
      expect(await found(), isNull);
      expect(store.creditBalance('4010'), 0);
      expect(
        store.doc('journal_entries', 'e1')!['memo'],
        'Deleted · Invoice INV-7 — Globex',
      );
    });
  }

  group('an entry that is still syncing is refused, and stays as it is:', () {
    Future<void> refused() async {
      final header = store.doc('journal_entries', 'e1');
      await expectLater(cancel(), throwsA(isA<EntryNotSyncedException>()));
      expect(store.doc('journal_entries', 'e1'), header);
    }

    test('nothing of it is here', () async {
      store.collections.remove('journal_entries');
      await refused();
      // A draft has no entry to wait for.
      await cancel(mustExist: false);
    });

    test('its lines are not here', () async {
      store.collections.remove('journal_lines');
      await refused();
    });

    test('one of its lines is not here', () async {
      store.collections['journal_lines']!.remove('e1_4010');
      await refused();
      expect(store.creditBalance('1100'), -11800);
    });
  });

  test('entries are found by their reference', () async {
    Future<List<String>> ids(String reference) => ledger
        .transactionIdsByReference(businessId: _biz, reference: reference);
    expect(await ids('INV-7'), ['INV-7']);
    expect(await ids('RCT-INV-7'), isEmpty);
  });
}
