import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/ditto_accounting_ledger_repository.dart';
import 'package:flipper_accounting/fiscal_period.dart';
import 'package:flipper_accounting/fiscal_period_row_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/in_memory_accounting_store.dart';

const _biz = 'biz';

/// A store where [months] (`YYYY-MM`) are closed.
InMemoryAccountingStore _storeWithClosed(List<String> months) {
  final store = InMemoryAccountingStore();
  for (final key in months) {
    _setMonth(store, key, FiscalPeriodStatus.closed);
  }
  return store;
}

void _setMonth(
  InMemoryAccountingStore store,
  String key,
  FiscalPeriodStatus status,
) {
  final id = '${_biz}_$key';
  final period = FiscalPeriod.openMonth(
    DateTime.parse('$key-01'),
    name: key,
  ).copyWith(status: status);
  store.collections.putIfAbsent('fiscal_periods', () => {})[id] = {
    '_id': id,
    ...FiscalPeriodRowMapper.toRow(businessId: _biz, period: period, id: id),
  };
}

JournalEntry _entry(
  String date, {
  JournalStatus status = JournalStatus.posted,
}) => JournalEntry(
  id: 'JE-1',
  date: date,
  memo: 'Rent',
  ref: 'R-1',
  status: status,
  src: 'Manual',
  lines: const [
    JournalLine(ac: '6010', dr: 500),
    JournalLine(ac: '1010', cr: 500),
  ],
);

/// Counts the reads of the closed months, and fails them when asked to.
class _PeriodReads extends InMemoryAccountingStore {
  int count = 0;
  bool fail = false;

  @override
  Future<List<Map<String, dynamic>>> queryCollection(
    String collection,
    String query,
    Map<String, dynamic> arguments,
  ) {
    if (collection == ClosedPeriods.collection) {
      count++;
      if (fail) throw StateError('store closed');
    }
    return super.queryCollection(collection, query, arguments);
  }
}

void main() {
  Future<Map<String, dynamic>> save(
    InMemoryAccountingStore store,
    JournalEntry entry, {
    ClosedPeriodRule rule = ClosedPeriodRule.postLater,
  }) async {
    await DittoAccountingLedgerRepository(
      store,
      closedPeriodRule: rule,
    ).createJournalEntry(businessId: _biz, entry: entry, entryId: 'e1');
    return store.doc('journal_entries', 'e1')!;
  }

  group('a new entry', () {
    test('in a closed month goes on the next open day with its date', () async {
      final store = _storeWithClosed(['2025-10', '2025-11']);
      final row = await save(store, _entry('30 Oct 2025'));
      expect(row['entryDate'], startsWith('2025-12-01'));
      expect(row['entry_date'], row['entryDate']);
      expect(row['memo'], 'Rent · dated 30 Oct 2025');
      expect(store.linesOf('e1'), [('6010', 500, 0), ('1010', 0, 500)]);
    });

    test('in an open month keeps its date', () async {
      final store = _storeWithClosed(['2025-10']);
      final row = await save(store, _entry('1 Nov 2025'));
      expect(row['entryDate'], startsWith('2025-11-01'));
      expect(row['memo'], 'Rent');
    });

    test('is refused in a closed month when Books asks for it', () async {
      final store = _storeWithClosed(['2025-10']);
      await expectLater(
        save(store, _entry('1 Oct 2025'), rule: ClosedPeriodRule.refuse),
        throwsA(
          isA<ClosedPeriodException>()
              .having((e) => e.month, 'month', 'Oct 2025')
              .having((e) => '$e', 'text', contains('Reopen it')),
        ),
      );
      expect(store.all('journal_entries'), isEmpty);
      expect(store.all('journal_lines'), isEmpty);
    });
  });

  group('an open entry given a date in a closed month', () {
    Future<InMemoryAccountingStore> change(ClosedPeriodRule rule) async {
      final store = _storeWithClosed(['2025-10']);
      await save(store, _entry('1 Nov 2025'), rule: rule);
      await DittoAccountingLedgerRepository(
        store,
        closedPeriodRule: rule,
      ).updateJournalEntry(
        businessId: _biz,
        entryId: 'e1',
        entry: _entry('30 Oct 2025', status: JournalStatus.draft),
      );
      return store;
    }

    test('is refused in Books', () async {
      await expectLater(
        change(ClosedPeriodRule.refuse),
        throwsA(isA<ClosedPeriodException>()),
      );
    });

    // Undoing an SMS transfer on a till writes the SMS's own date.
    test('stays out of that month on a till', () async {
      final store = await change(ClosedPeriodRule.postLater);
      final row = store.doc('journal_entries', 'e1')!;
      expect(row['entryDate'], startsWith('2025-11-01'));
      expect(row['status'], 'draft');
    });
  });

  group('the entry of a document that was edited', () {
    const lines = [
      JournalLine(ac: '1100', dr: 50),
      JournalLine(ac: '4010', cr: 50),
    ];

    Future<InMemoryAccountingStore> revise({
      List<String> closed = const [],
      String memo = 'edited',
      List<JournalLine> to = lines,
      bool totalOnly = false,
    }) async {
      final store = _storeWithClosed(const []);
      await save(store, _entry('30 Oct 2025'));
      // The same 500 on 6010 in two rows, one with an id of its own.
      final rows = store.collections['journal_lines']!;
      final rent = rows['e1_6010']!;
      rows['other'] = {...rent, '_id': 'other', 'id': 'other', 'debit': 200};
      rows['e1_6010'] = {...rent, 'debit': 300};
      for (final month in closed) {
        _setMonth(store, month, FiscalPeriodStatus.closed);
      }
      await DittoAccountingLedgerRepository(
        store,
        closedPeriodRule: ClosedPeriodRule.refuse,
      ).reviseJournalEntry(
        businessId: _biz,
        entryId: 'e1',
        memo: memo,
        lines: to,
        totalOnly: totalOnly,
      );
      return store;
    }

    test('takes the new amounts and keeps its day and status', () async {
      final store = await revise();
      final row = store.doc('journal_entries', 'e1')!;
      expect(row['memo'], 'edited');
      expect(row['entryDate'], startsWith('2025-10-30'));
      expect(row['status'], 'posted');
      expect(
        store.linesOf('e1').where((l) => l.$2 != 0 || l.$3 != 0),
        unorderedEquals([('1100', 50, 0), ('4010', 0, 50)]),
      );
    });

    test('is refused in a closed month, and stays as it was', () async {
      await expectLater(
        revise(closed: ['2025-10']),
        throwsA(isA<ClosedPeriodException>()),
      );
    });

    test('moves an amount to another account, unless only the total '
        'matters', () async {
      final memo = _entry('30 Oct 2025').memo;
      const moved = [
        JournalLine(ac: '6010', dr: 500),
        JournalLine(ac: '1020', cr: 500),
      ];
      List<(String, int, int)> amounts(InMemoryAccountingStore store) => [
        for (final l in store.linesOf('e1'))
          if (l.$2 != 0 || l.$3 != 0) l,
      ];
      expect(
        amounts(await revise(memo: memo, to: moved)),
        unorderedEquals([('6010', 500, 0), ('1020', 0, 500)]),
      );
      expect(
        amounts(await revise(memo: memo, to: moved, totalOnly: true)),
        unorderedEquals([('6010', 300, 0), ('6010', 200, 0), ('1010', 0, 500)]),
      );
    });

    test('is finished when a first try stopped half way', () async {
      final store = await revise(totalOnly: true);
      store.collections['journal_lines']!['e1_4010']!['credit'] = 0;
      await DittoAccountingLedgerRepository(store).reviseJournalEntry(
        businessId: _biz,
        entryId: 'e1',
        memo: 'edited',
        lines: lines,
        totalOnly: true,
      );
      expect(store.creditBalance('4010'), 50);
    });

    test('is not touched when its memo and total are the same', () async {
      final entry = _entry('30 Oct 2025');
      final store = await revise(
        closed: ['2025-10'],
        memo: entry.memo,
        to: entry.lines,
      );
      expect(store.doc('journal_entries', 'e1')!['memo'], entry.memo);
    });
  });

  group('a till posting many entries', () {
    Future<void> post(_PeriodReads store) async {
      final ledger = DittoAccountingLedgerRepository(store);
      for (final id in ['a', 'b', 'c']) {
        await ledger.createJournalEntry(
          businessId: _biz,
          entry: _entry('30 Oct 2025'),
          entryId: id,
        );
      }
    }

    test('reads the closed months once', () async {
      final store = _PeriodReads();
      _setMonth(store, '2025-10', FiscalPeriodStatus.closed);
      await post(store);
      expect(store.count, 1);
      for (final row in store.all('journal_entries')) {
        expect(row['entryDate'], startsWith('2025-11-01'));
      }
    });

    test('goes on when they cannot be read', () async {
      final store = _PeriodReads()..fail = true;
      await post(store);
      expect(store.all('journal_entries'), hasLength(3));
      expect(
        store.doc('journal_entries', 'a')!['entryDate'],
        startsWith('2025-10-30'),
      );
    });
  });

  group('an entry already in a closed month', () {
    late InMemoryAccountingStore store;
    late DittoAccountingLedgerRepository ledger;

    setUp(() async {
      store = _storeWithClosed([]);
      ledger = DittoAccountingLedgerRepository(store);
      await save(store, _entry('14 Oct 2025', status: JournalStatus.pending));
      _setMonth(store, '2025-10', FiscalPeriodStatus.locked);
    });

    test('cannot be changed until the month is reopened', () async {
      Future<void> change() => ledger.updateJournalEntry(
        businessId: _biz,
        entryId: 'e1',
        entry: _entry('14 Oct 2025', status: JournalStatus.draft),
      );
      await expectLater(change(), throwsA(isA<ClosedPeriodException>()));
      expect(store.doc('journal_entries', 'e1')!['status'], 'pending');

      _setMonth(store, '2025-10', FiscalPeriodStatus.open);
      await change();
      expect(store.doc('journal_entries', 'e1')!['status'], 'draft');
    });

    test('cannot be approved until the month is reopened', () async {
      Future<bool> approve() => ledger.postJournalEntry(
        businessId: _biz,
        entryId: 'e1',
        onlyIfPending: true,
      );
      await expectLater(approve(), throwsA(isA<ClosedPeriodException>()));

      _setMonth(store, '2025-10', FiscalPeriodStatus.open);
      expect(await approve(), isTrue);
    });

    test('approving an entry that is not there changes nothing', () async {
      expect(
        await ledger.postJournalEntry(
          businessId: _biz,
          entryId: 'gone',
          onlyIfPending: true,
        ),
        isFalse,
      );
    });
  });

  test('a record made before the close stays in its month', () {
    final november = FiscalPeriod(
      key: '2025-11',
      name: 'Nov 2025',
      startsOn: DateTime.utc(2025, 11),
      endsOn: DateTime.utc(2025, 11, 30),
      status: FiscalPeriodStatus.closed,
      closedAt: DateTime(2025, 12, 5, 9),
    );
    DateTime? moved(DateTime recordedAt) => ClosedPeriods([
      november,
    ]).firstOpenAfter(DateTime(2025, 11, 30), recordedAt: recordedAt);
    expect(moved(DateTime(2025, 11, 28)), isNull);
    expect(moved(DateTime(2025, 12, 5, 8)), isNull);
    expect(moved(DateTime(2025, 12, 5, 10)), DateTime(2025, 12));
  });

  test('a stored month without dates is the month of its key', () {
    final period = FiscalPeriodRowMapper.fromRow({
      'periodKey': '2025-11',
      'status': 'closed',
    });
    expect(period.startsOn, DateTime.utc(2025, 11));
    expect(period.endsOn, DateTime.utc(2025, 11, 30));
    // Naming who closed it leaves it closed.
    expect(period.copyWith(closedBy: 'Ana').isClosed, isTrue);
  });

  test('a month closed early takes entries until it is over', () async {
    final store = _storeWithClosed(['2025-10']);
    final during = await ClosedPeriods.read(
      store,
      _biz,
      now: DateTime(2025, 10, 31, 23),
    );
    final after = await ClosedPeriods.read(
      store,
      _biz,
      now: DateTime(2025, 11, 1),
    );
    final day = DateTime(2025, 10, 31, 22);
    expect(during.firstOpenAfter(day), isNull);
    expect(after.firstOpenAfter(day), DateTime(2025, 11, 1));
    expect(after.firstOpenAfter(DateTime(2025, 9, 30)), isNull);
  });
}
