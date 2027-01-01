import 'package:flipper_accounting/accounting_ledger_repository.dart';
import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/ditto_accounting_ledger_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/in_memory_accounting_store.dart';

const _biz = 'biz';

void main() {
  late InMemoryAccountingStore store;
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

  Future<void> delete({bool posted = true}) => ledger.deleteDocument(
    businessId: _biz,
    documentId: 'doc-7',
    transactionId: 'INV-7',
    source: 'Invoice',
    posted: posted,
  );

  Future<void> save() => store.upsertAccountingDocument(_biz, {}, 'doc-7');

  bool saved() => store.doc('accounting_documents', 'doc-7') != null;

  Future<String?> found() => ledger.findEntryIdByTransactionId(
    businessId: _biz,
    transactionId: 'INV-7',
  );

  setUp(() async {
    store = InMemoryAccountingStore();
    ledger = DittoAccountingLedgerRepository(
      store,
      closedPeriodRule: ClosedPeriodRule.refuse,
    );
    await post('e1');
    await save();
    await store.upsertAccountingDocument(_biz, {}, 'doc-8');
  });

  test('it goes, its amounts leave the books and its number is free', () async {
    await delete();
    for (final account in ['1100', '4010', '2100']) {
      expect(store.creditBalance(account), 0);
    }
    final row = store.doc('journal_entries', 'e1')!;
    expect(row['memo'], 'Deleted · Invoice INV-7 — Globex');
    expect(row['entryDate'], startsWith('2025-10-30'));
    expect(row['transaction_id'], row['transactionId']);
    expect(await found(), isNull);

    expect(store.all('accounting_documents').single['_id'], 'doc-8');
  });

  test('an entry posted twice is taken out twice', () async {
    await post('e2');
    await delete();
    expect(store.creditBalance('4010'), 0);
    expect(await found(), isNull);
  });

  test("a bill's entry under the same number stays", () async {
    await delete();
    await post('e2', src: 'Bill');
    await delete(posted: false);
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
    await expectLater(delete(), throwsA(isA<ClosedPeriodException>()));
    expect(await found(), 'e1');
    expect(saved(), isTrue);
    expect(store.creditBalance('4010'), 10000);
  });

  test('a failure changes nothing, and trying again deletes it', () async {
    final before = store.doc('journal_entries', 'e1');
    store.transactionError = StateError('down');
    await expectLater(delete(), throwsStateError);
    expect(saved(), isTrue);
    expect(store.doc('journal_entries', 'e1'), before);
    expect(store.creditBalance('4010'), 10000);

    store.transactionError = null;
    await delete();
    expect(saved(), isFalse);
    expect(await found(), isNull);
  });

  group('an entry that is still syncing is refused, and stays as it is:', () {
    Future<void> refused() async {
      final header = store.doc('journal_entries', 'e1');
      await expectLater(delete(), throwsA(isA<EntryNotSyncedException>()));
      expect(store.doc('journal_entries', 'e1'), header);
      expect(saved(), isTrue);
    }

    test('nothing of it is here', () async {
      store.collections.remove('journal_entries');
      await refused();
      // A draft has no entry to wait for.
      await delete(posted: false);
    });

    test('a new document has the number of a deleted one', () async {
      await delete();
      await save();
      await refused();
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
