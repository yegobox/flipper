import 'dart:async';
import 'dart:math';

import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/ditto_accounting_ledger_repository.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/dql_accounting_store.dart';
import 'helpers/legacy_journal_entries.dart';

const _biz = '89ed8709-172d-4524-bab8-5f9d31f98657';
const _other = '0b9c6c8e-1111-4222-8333-944455556666';

/// A busy hotel's ledger with every shape the old code handled: ISO,
/// 1970-remapped and `d MMM y` dates, undated rows, snake-only keys, lines
/// with no business id (camel and snake entry refs), orphan lines whose
/// header sits under another business or is missing, and same-day ties.
DqlAccountingStore _seed({int entries = 3000, int orphans = 150}) {
  final store = DqlAccountingStore();
  final rnd = Random(7);
  const statuses = ['posted', 'posted', 'posted', 'pending', 'draft'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  for (var i = 0; i < entries; i++) {
    final id =
        'je_${_biz}_txn$i'
        '_sale';
    final m = 1 + rnd.nextInt(11);
    final d = 1 + rnd.nextInt(28);
    final mm = m.toString().padLeft(2, '0');
    final dd = d.toString().padLeft(2, '0');
    final Object? date = switch (i % 10) {
      0 => '1970-$mm-${dd}T00:00:00.000Z',
      1 => '$d ${months[m - 1]} 2026',
      2 => null,
      _ => '2026-$mm-${dd}T00:00:00.000',
    };
    store.put('journal_entries', {
      '_id': id,
      'id': id,
      if (i % 7 != 0) 'businessId': _biz,
      'business_id': _biz,
      'entryNumber': 'JE-${i.toString().padLeft(5, '0')}',
      'memo': 'Sale · $i',
      'reference': 'R$i',
      'status': statuses[i % statuses.length],
      'source': 'POS',
      if (date != null) 'entryDate': date,
    });
    final lineCount = 2 + rnd.nextInt(3);
    for (var k = 0; k < lineCount; k++) {
      final ac = ['1010', '4010', '2100', '5010', '1200'][k];
      final noBusiness = i % 10 == 5;
      final snakeRef = noBusiness && i % 20 == 5;
      store.put('journal_lines', {
        '_id': '${id}_$ac',
        if (!snakeRef) 'journalEntryId': id,
        'journal_entry_id': id,
        'accountCode': ac,
        'debit': k == 0 ? 1000 + i : 0,
        'credit': k == 0 ? 0 : 500,
        if (!noBusiness) 'businessId': _biz,
      });
    }
  }
  for (var i = 0; i < orphans; i++) {
    final id = i.isEven
        ? 'je_${_biz}_orph$i'
              '_sale'
        : 'je_${_biz}_orph$i'
              '_pay_k$i';
    if (i % 3 == 0) {
      // Header exists, but under another business: found by id.
      store.put('journal_entries', {
        '_id': id,
        'businessId': _other,
        'entryNumber': 'JE-X$i',
        'status': 'posted',
        'entryDate': '2026-11-0${1 + i % 9}T00:00:00.000',
      });
    }
    store.put('journal_lines', {
      '_id': '${id}_1010',
      'journalEntryId': id,
      'accountCode': '1010',
      'debit': 10 + i,
      'credit': 0,
      'businessId': _biz,
    });
  }
  // Another business's ledger stays out.
  for (var i = 0; i < 50; i++) {
    final id =
        'je_${_other}_t$i'
        '_sale';
    store.put('journal_entries', {
      '_id': id,
      'businessId': _other,
      'status': 'posted',
      'entryDate': '2026-11-02T00:00:00.000',
    });
    store.put('journal_lines', {
      '_id': '${id}_1010',
      'journalEntryId': id,
      'accountCode': '1010',
      'debit': 1,
      'businessId': _other,
    });
  }
  return store;
}

List<Object?> _shape(List<JournalEntry> entries) => [
  for (final e in entries)
    [
      e.id,
      e.uuid,
      e.date,
      e.memo,
      e.ref,
      e.status.name,
      e.src,
      [for (final l in e.lines) '${l.ac}:${l.dr}:${l.cr}'],
    ],
];

final _ranges = <String, (DateTime?, DateTime?)>{
  'period (Nov)': (DateTime(2026, 11, 1), DateTime(2026, 11, 30)),
  'through period end': (null, DateTime(2026, 11, 30)),
  'quarter': (DateTime(2026, 1, 1), DateTime(2026, 3, 31)),
  'unbounded': (null, null),
};

void main() {
  // Mapping on another isolate is timing-dependent; the tests below assert
  // read counts and event order, so they map in place. One test covers the
  // isolate path.
  setUp(() => ledgerOffUiMapMinRows = 1 << 30);
  tearDown(() {
    ledgerOffUiMapMinRows = 400;
    PerfTrack.track = PerfTrack.untracked;
  });

  group('watchJournalEntries', () {
    test('mapping on another isolate gives the same entries', () async {
      final store = _seed();
      final repo = DittoAccountingLedgerRepository(store);
      final expected = await legacyJournalEntries(
        store,
        businessId: _biz,
        startDate: null,
        endDate: null,
      );
      ledgerOffUiMapMinRows = 0;
      final actual = await repo.watchJournalEntries(businessId: _biz).first;
      expect(_shape(actual), _shape(expected));
    });

    test('returns exactly what the old implementation returned', () async {
      final store = _seed();
      final repo = DittoAccountingLedgerRepository(store);
      for (final MapEntry(key: name, value: (start, end)) in _ranges.entries) {
        final expected = await legacyJournalEntries(
          store,
          businessId: _biz,
          startDate: start,
          endDate: end,
        );
        final actual = await repo
            .watchJournalEntries(
              businessId: _biz,
              startDate: start,
              endDate: end,
            )
            .first;
        expect(expected, isNotEmpty, reason: name);
        expect(_shape(actual), _shape(expected), reason: name);
      }
    });

    test(
      'a refresh runs a fixed number of queries, whatever the size',
      () async {
        Future<int> queriesFor(int entries, int orphans) async {
          final store = _seed(entries: entries, orphans: orphans);
          final repo = DittoAccountingLedgerRepository(store);
          store.queries.clear();
          await repo.watchJournalEntries(businessId: _biz).first;
          return store.queries.length;
        }

        final small = await queriesFor(300, 15);
        final large = await queriesFor(3000, 150);
        // Headers, lines, orphan headers, camel and snake line lookups.
        expect(large, 5);
        expect(small, large);

        // The old code ran one query per orphan and per header without lines.
        final legacyStore = _seed(entries: 3000, orphans: 150);
        legacyStore.queries.clear();
        await legacyJournalEntries(legacyStore, businessId: _biz);
        expect(legacyStore.queries.length, greaterThan(400));
      },
    );

    test('the period and through-end streams share one source', () async {
      final store = _seed(entries: 200, orphans: 10);
      final repo = DittoAccountingLedgerRepository(store);
      final period = repo
          .watchJournalEntries(
            businessId: _biz,
            startDate: DateTime(2026, 11, 1),
            endDate: DateTime(2026, 11, 30),
          )
          .listen((_) {});
      final throughEnd = repo
          .watchJournalEntries(
            businessId: _biz,
            endDate: DateTime(2026, 11, 30),
          )
          .listen((_) {});
      await pumpEventQueue();

      expect(repo.ledgerSourceCount, 1);
      // One change feed per collection, not per caller.
      expect(store.activeChangeFeeds, 2);
      expect(store.queriesOf('journal_entries', 'businessId'), 1);

      await period.cancel();
      expect(repo.ledgerSourceCount, 1);
      await throughEnd.cancel();
      expect(repo.ledgerSourceCount, 0);
      expect(store.activeChangeFeeds, 0);
    });

    test('a burst of changes is read once', () async {
      final store = _seed(entries: 200, orphans: 10);
      final repo = DittoAccountingLedgerRepository(store);
      final emitted = <List<JournalEntry>>[];
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen(emitted.add);
      await pumpEventQueue();
      expect(emitted, hasLength(1));
      final before = store.queriesOf('journal_entries', 'businessId');

      store.put('journal_entries', {
        '_id': 'je_${_biz}_late_sale',
        'businessId': _biz,
        'entryNumber': 'JE-LATE',
        'status': 'posted',
        'entryDate': '2026-11-09T00:00:00.000',
      });
      for (var i = 0; i < 50; i++) {
        store.notifyChange(i.isEven ? 'journal_entries' : 'journal_lines');
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(store.queriesOf('journal_entries', 'businessId') - before, 1);
      expect(emitted, hasLength(2));
      expect(emitted.first.map((e) => e.id), isNot(contains('JE-LATE')));
      expect(emitted.last.map((e) => e.id), contains('JE-LATE'));
      await sub.cancel();
    });

    test('changes during a refresh trigger exactly one more', () async {
      final store = _seed(entries: 50, orphans: 0);
      final gate = Completer<void>();
      store.beforeQuery = (q) async {
        if (q.contains('FROM journal_lines WHERE businessId'))
          await gate.future;
      };
      final repo = DittoAccountingLedgerRepository(store);
      final emitted = <List<JournalEntry>>[];
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen(emitted.add);
      await pumpEventQueue();
      for (var i = 0; i < 10; i++) {
        store.notifyChange('journal_entries');
      }
      store.beforeQuery = null;
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(store.queriesOf('journal_entries', 'businessId'), 2);
      expect(emitted, hasLength(2));
      await sub.cancel();
    });

    test(
      'a late listener gets the current ledger without a new read',
      () async {
        final store = _seed(entries: 100, orphans: 5);
        final repo = DittoAccountingLedgerRepository(store);
        final first = repo.watchJournalEntries(businessId: _biz).listen((_) {});
        await pumpEventQueue();
        final reads = store.queriesOf('journal_entries', 'businessId');

        final late = await repo
            .watchJournalEntries(
              businessId: _biz,
              startDate: DateTime(2026, 11, 1),
              endDate: DateTime(2026, 11, 30),
            )
            .first;
        expect(store.queriesOf('journal_entries', 'businessId'), reads);
        final expected = await legacyJournalEntries(
          store,
          businessId: _biz,
          startDate: DateTime(2026, 11, 1),
          endDate: DateTime(2026, 11, 30),
        );
        expect(_shape(late), _shape(expected));
        await first.cancel();
      },
    );

    test(
      'a failed read surfaces as an error and the next change recovers',
      () async {
        final store = _seed(entries: 20, orphans: 0);
        var fail = true;
        store.beforeQuery = (q) async {
          if (fail && q.contains('FROM journal_entries WHERE businessId')) {
            throw StateError('ditto closed');
          }
        };
        final repo = DittoAccountingLedgerRepository(store);
        final errors = <Object>[];
        final emitted = <List<JournalEntry>>[];
        final sub = repo
            .watchJournalEntries(businessId: _biz)
            .listen(emitted.add, onError: errors.add);
        await pumpEventQueue();
        expect(errors, hasLength(1));
        expect(emitted, isEmpty);

        fail = false;
        store.notifyChange('journal_entries');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(emitted, hasLength(1));
        expect(emitted.single, hasLength(20));
        await sub.cancel();
      },
    );

    test(
      'a late listener after a failed read gets a fresh read, not silence',
      () async {
        final store = _seed(entries: 20, orphans: 0);
        var fail = true;
        store.beforeQuery = (q) async {
          if (fail && q.contains('FROM journal_entries WHERE businessId')) {
            throw StateError('ditto closed');
          }
        };
        final repo = DittoAccountingLedgerRepository(store);
        final first = repo
            .watchJournalEntries(businessId: _biz)
            .listen((_) {}, onError: (_) {});
        await pumpEventQueue();
        expect(store.queriesOf('journal_entries', 'businessId'), 1);

        // Ditto recovers, but nothing changes: the period switch alone must
        // bring the ledger.
        fail = false;
        final late = await repo
            .watchJournalEntries(
              businessId: _biz,
              startDate: DateTime(2026, 1, 1),
              endDate: DateTime(2026, 12, 31),
            )
            .first
            .timeout(const Duration(seconds: 2));
        expect(late, isNotEmpty);
        expect(store.queriesOf('journal_entries', 'businessId'), 2);
        await first.cancel();
      },
    );

    test('a change feed error reaches listeners and only that feed is '
        're-registered', () async {
      final saved = DittoAccountingLedgerRepository.changeFeedRetry;
      DittoAccountingLedgerRepository.changeFeedRetry = const Duration(
        milliseconds: 50,
      );
      addTearDown(
        () => DittoAccountingLedgerRepository.changeFeedRetry = saved,
      );
      final store = _seed(entries: 5, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final emitted = <List<JournalEntry>>[];
      final errors = <Object>[];
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen(emitted.add, onError: errors.add);
      await pumpEventQueue();
      final reads = store.queriesOf('journal_entries', 'businessId');

      store.failChangeFeeds(
        StateError('observer gone'),
        collection: 'journal_lines',
      );
      await pumpEventQueue();
      expect(errors, [isA<StateError>()]);
      expect(emitted, hasLength(1));
      expect(store.changeFeedsOn('journal_lines'), 0);
      expect(store.changeFeedsOn('journal_entries'), 1);

      // Registered again, and what it may have missed is read once.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.changeFeedsOn('journal_lines'), 1);
      expect(store.changeFeedsOn('journal_entries'), 1);
      expect(store.queriesOf('journal_entries', 'businessId'), reads + 1);
      expect(emitted, hasLength(2));

      // The new feed works.
      store.notifyChange('journal_lines');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(emitted, hasLength(3));
      await sub.cancel();
      expect(store.activeChangeFeeds, 0);
    });

    test(
      'a failed read is retried with no change and no new listener',
      () async {
        final saved = DittoAccountingLedgerRepository.readRetry;
        DittoAccountingLedgerRepository.readRetry = const Duration(
          milliseconds: 50,
        );
        addTearDown(() => DittoAccountingLedgerRepository.readRetry = saved);
        final store = _seed(entries: 20, orphans: 0);
        var failures = 2;
        store.beforeQuery = (q) async {
          if (failures > 0 &&
              q.contains('FROM journal_entries WHERE businessId')) {
            failures--;
            throw StateError('ditto closed');
          }
        };
        final repo = DittoAccountingLedgerRepository(store);
        final errors = <Object>[];
        final emitted = <List<JournalEntry>>[];
        final sub = repo
            .watchJournalEntries(businessId: _biz)
            .listen(emitted.add, onError: errors.add);

        // Fails twice, then reads on its own.
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        expect(errors, hasLength(2));
        expect(emitted.single, hasLength(20));
        final reads = store.queriesOf('journal_entries', 'businessId');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(store.queriesOf('journal_entries', 'businessId'), reads);
        await sub.cancel();
      },
    );

    test('cancelling stops a pending read retry', () async {
      final saved = DittoAccountingLedgerRepository.readRetry;
      DittoAccountingLedgerRepository.readRetry = const Duration(
        milliseconds: 50,
      );
      addTearDown(() => DittoAccountingLedgerRepository.readRetry = saved);
      final store = _seed(entries: 5, orphans: 0);
      store.beforeQuery = (q) async {
        if (q.contains('FROM journal_entries WHERE businessId')) {
          throw StateError('ditto closed');
        }
      };
      final repo = DittoAccountingLedgerRepository(store);
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen((_) {}, onError: (_) {});
      await pumpEventQueue();
      await sub.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 1);
    });

    test('cancelling before a feed retry stops it', () async {
      final saved = DittoAccountingLedgerRepository.changeFeedRetry;
      DittoAccountingLedgerRepository.changeFeedRetry = const Duration(
        milliseconds: 50,
      );
      addTearDown(
        () => DittoAccountingLedgerRepository.changeFeedRetry = saved,
      );
      final store = _seed(entries: 5, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen((_) {}, onError: (_) {});
      await pumpEventQueue();
      store.failChangeFeeds(StateError('observer gone'));
      await pumpEventQueue();
      await sub.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(store.activeChangeFeeds, 0);
    });

    test('every refresh is reported to the perf trail', () async {
      final labels = <String>[];
      PerfTrack.track = <T>(String label, Future<T> Function() body) {
        labels.add(label);
        return body();
      };
      final store = _seed(entries: 10, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      await repo.watchJournalEntries(businessId: _biz).first;
      expect(labels, ['books.ledger_refresh']);
    });

    test('cancelling mid-refresh drops the result quietly', () async {
      final store = _seed(entries: 10, orphans: 0);
      final gate = Completer<void>();
      store.beforeQuery = (q) async {
        if (q.contains('FROM journal_lines WHERE businessId'))
          await gate.future;
      };
      final repo = DittoAccountingLedgerRepository(store);
      final sub = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();
      store.notifyChange('journal_entries');
      await sub.cancel();
      expect(repo.ledgerSourceCount, 0);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 1);
    });

    // Books' providers are not auto-dispose, so leaving Books pauses them
    // (Riverpod 3) instead of cancelling. A paused caller must not keep the
    // journal's reads running off-screen, and must not make the till
    // register the journal's observers again when it comes back: each
    // registration is a synchronous Ditto call on the UI thread.
    test(
      'a paused caller stops the reads, keeps the feeds, and catches up once '
      'on resume, buffering nothing',
      () async {
        final store = _seed(entries: 20, orphans: 0);
        final repo = DittoAccountingLedgerRepository(store);
        final emitted = <List<JournalEntry>>[];
        final sub = repo
            .watchJournalEntries(businessId: _biz)
            .listen(emitted.add);
        await pumpEventQueue();
        expect(emitted, hasLength(1));
        expect(store.changeFeedsOpened, 2);

        sub.pause();
        await pumpEventQueue();
        expect(repo.ledgerSourceCount, 1);
        expect(store.activeChangeFeeds, 2);

        // A day of sales on the POS while Books is closed.
        for (var i = 0; i < 20; i++) {
          store.notifyChange('journal_entries');
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(store.queriesOf('journal_entries', 'businessId'), 1);

        sub.resume();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        // No new observer, one catch-up read.
        expect(store.changeFeedsOpened, 2);
        expect(store.queriesOf('journal_entries', 'businessId'), 2);
        // Only the fresh read arrives: nothing piled up while paused.
        expect(emitted, hasLength(2));
        await sub.cancel();
        expect(repo.ledgerSourceCount, 0);
        expect(store.activeChangeFeeds, 0);
      },
    );

    test('resuming with nothing changed reads nothing and hands over the '
        'journal it has', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final emitted = <List<JournalEntry>>[];
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen(emitted.add);
      await pumpEventQueue();

      sub.pause();
      await pumpEventQueue();
      sub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(store.changeFeedsOpened, 2);
      expect(store.queriesOf('journal_entries', 'businessId'), 1);
      expect(emitted, hasLength(2));
      expect(emitted.last, hasLength(20));
      await sub.cancel();
    });

    test('a refresh already due when the caller pauses waits for it to '
        'resume', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final sub = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();

      // The change arms the coalesce timer; the pause comes before it fires.
      store.notifyChange('journal_entries');
      await pumpEventQueue();
      sub.pause();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 1);

      sub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 2);
      await sub.cancel();
    });

    test(
      'a failed read is retried on resume when nothing else changed',
      () async {
        final store = _seed(entries: 20, orphans: 0);
        var fail = true;
        store.beforeQuery = (q) async {
          if (fail && q.contains('FROM journal_entries WHERE businessId')) {
            throw StateError('ditto closed');
          }
        };
        final repo = DittoAccountingLedgerRepository(store);
        final errors = <Object>[];
        final emitted = <List<JournalEntry>>[];
        final sub = repo
            .watchJournalEntries(businessId: _biz)
            .listen(emitted.add, onError: errors.add);
        await pumpEventQueue();
        expect(errors, hasLength(1));

        sub.pause();
        await pumpEventQueue();
        fail = false;
        sub.resume();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(emitted.single, hasLength(20));
        await sub.cancel();
      },
    );

    test('pausing or resuming twice, or cancelling while paused, keeps the '
        'count right', () async {
      final store = _seed(entries: 5, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final sub = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();

      sub.pause();
      sub.pause();
      sub.resume();
      sub.resume();
      await pumpEventQueue();
      sub.pause();
      await pumpEventQueue();
      await sub.cancel();
      expect(repo.ledgerSourceCount, 0);
      expect(store.activeChangeFeeds, 0);
    });

    test('a paused caller leaves the source to callers still watching, and '
        'gets the latest journal at once on resume', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final paused = <List<JournalEntry>>[];
      final hidden = repo
          .watchJournalEntries(businessId: _biz)
          .listen(paused.add);
      final visible = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();

      hidden.pause();
      await pumpEventQueue();
      expect(repo.ledgerSourceCount, 1);
      expect(store.activeChangeFeeds, 2);

      // The visible caller keeps the source current.
      store.notifyChange('journal_entries');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 2);

      hidden.resume();
      await pumpEventQueue();
      // Served from the shared source without another read.
      expect(store.queriesOf('journal_entries', 'businessId'), 2);
      expect(paused, hasLength(2));

      await hidden.cancel();
      await visible.cancel();
      expect(repo.ledgerSourceCount, 0);
      expect(store.activeChangeFeeds, 0);
    });

    test('a caller attaching to a current source gets its journal at once '
        'without a read', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final hidden = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();
      hidden.pause();
      await pumpEventQueue();

      final joinedRows = <List<JournalEntry>>[];
      final joined = repo
          .watchJournalEntries(businessId: _biz)
          .listen(joinedRows.add);
      await pumpEventQueue();
      expect(joinedRows.single, hasLength(20));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 1);

      await hidden.cancel();
      await joined.cancel();
    });

    test('a caller attaching to a source that went stale while every caller '
        'was paused gets the caught-up journal, not the stale one', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final hidden = repo.watchJournalEntries(businessId: _biz).listen((_) {});
      await pumpEventQueue();
      hidden.pause();
      await pumpEventQueue();

      _addSale(store, 'late');
      store.notifyChange('journal_entries');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 1);

      final joinedRows = <List<JournalEntry>>[];
      final joined = repo
          .watchJournalEntries(businessId: _biz)
          .listen(joinedRows.add);
      await pumpEventQueue();
      // The stale journal is withheld ...
      expect(joinedRows, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      // ... and one catch-up read sends the current one.
      expect(store.queriesOf('journal_entries', 'businessId'), 2);
      expect(joinedRows.single, hasLength(21));

      await hidden.cancel();
      await joined.cancel();
    });

    test(
      'a second caller resuming before the catch-up read is done gets '
      'the caught-up journal, not the stale one, from that one read',
      () async {
        final store = _seed(entries: 20, orphans: 0);
        final repo = DittoAccountingLedgerRepository(store);
        final aRows = <List<JournalEntry>>[];
        final bRows = <List<JournalEntry>>[];
        final cRows = <List<JournalEntry>>[];
        final a = repo.watchJournalEntries(businessId: _biz).listen(aRows.add);
        final b = repo.watchJournalEntries(businessId: _biz).listen(bRows.add);
        final c = repo.watchJournalEntries(businessId: _biz).listen(cRows.add);
        await pumpEventQueue();
        a.pause();
        b.pause();
        c.pause();
        await pumpEventQueue();

        _addSale(store, 'late');
        store.notifyChange('journal_entries');
        await pumpEventQueue();

        final gate = Completer<void>();
        store.beforeQuery = (q) async {
          if (q.contains('FROM journal_lines WHERE businessId')) {
            await gate.future;
          }
        };
        a.resume();
        await pumpEventQueue();
        // Before the catch-up timer fires.
        b.resume();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        // While the catch-up read is in flight.
        c.resume();
        await pumpEventQueue();
        expect(aRows, hasLength(1));
        expect(bRows, hasLength(1));
        expect(cRows, hasLength(1));

        store.beforeQuery = null;
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(store.queriesOf('journal_entries', 'businessId'), 2);
        for (final rows in [aRows, bRows, cRows]) {
          expect(rows, hasLength(2));
          expect(rows.last, hasLength(21));
        }

        await a.cancel();
        await b.cancel();
        await c.cancel();
      },
    );

    test('a read that began before the journal went stale does not clear it: '
        'one more read follows on resume', () async {
      final store = _seed(entries: 20, orphans: 0);
      final repo = DittoAccountingLedgerRepository(store);
      final emitted = <List<JournalEntry>>[];
      final sub = repo
          .watchJournalEntries(businessId: _biz)
          .listen(emitted.add);
      await pumpEventQueue();

      final gate = Completer<void>();
      store.beforeQuery = (q) async {
        if (q.contains('FROM journal_lines WHERE businessId')) {
          await gate.future;
        }
      };
      store.notifyChange('journal_entries');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 2);

      // Paused mid-read, a sale lands after the read took its entries.
      sub.pause();
      _addSale(store, 'late');
      store.notifyChange('journal_entries');
      await pumpEventQueue();
      sub.resume();
      store.beforeQuery = null;
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(store.queriesOf('journal_entries', 'businessId'), 3);
      expect(emitted.last, hasLength(21));

      // That read left the journal current: nothing more on the next return.
      sub.pause();
      await pumpEventQueue();
      sub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(store.queriesOf('journal_entries', 'businessId'), 3);
      await sub.cancel();
    });
  });
}

/// A posted sale with two balanced lines.
void _addSale(DqlAccountingStore store, String tag) {
  final id = 'je_${_biz}_$tag';
  store.put('journal_entries', {
    '_id': id,
    'id': id,
    'businessId': _biz,
    'business_id': _biz,
    'entryNumber': 'JE-$tag',
    'status': 'posted',
    'source': 'POS',
    'entryDate': '2026-11-03T00:00:00.000',
  });
  for (final (ac, dr, cr) in [('1010', 100, 0), ('4010', 0, 100)]) {
    store.put('journal_lines', {
      '_id': '${id}_$ac',
      'journalEntryId': id,
      'accountCode': ac,
      'debit': dr,
      'credit': cr,
      'businessId': _biz,
    });
  }
}
