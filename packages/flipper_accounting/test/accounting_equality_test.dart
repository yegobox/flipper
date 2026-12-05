import 'dart:async';

import 'package:flipper_accounting/accounting_models.dart';
import 'package:flutter_test/flutter_test.dart';

JournalEntry _entry({
  String id = 'JE-1',
  String? uuid = 'u1',
  String date = '2026-12-01',
  String memo = 'Sale',
  String ref = 'r',
  JournalStatus status = JournalStatus.posted,
  String src = 'pos',
  List<JournalLine>? lines,
}) => JournalEntry(
  id: id,
  uuid: uuid,
  date: date,
  memo: memo,
  ref: ref,
  status: status,
  src: src,
  lines:
      lines ??
      const [
        JournalLine(ac: '1010', dr: 100),
        JournalLine(ac: '4010', cr: 100),
      ],
);

void main() {
  group('journalEntriesEqual', () {
    test('equal for separately built identical journals', () {
      expect(journalEntriesEqual([_entry()], [_entry()]), isTrue);
      expect(journalEntriesEqual(const [], const []), isTrue);
    });

    test('a different length is a change', () {
      expect(
        journalEntriesEqual([_entry()], [_entry(), _entry(id: 'JE-2')]),
        isFalse,
      );
    });

    test('every entry field is compared', () {
      final base = [_entry()];
      for (final changed in [
        _entry(id: 'JE-9'),
        _entry(uuid: 'u2'),
        _entry(uuid: null),
        _entry(date: '2026-12-02'),
        _entry(memo: 'Refund'),
        _entry(ref: 'x'),
        _entry(status: JournalStatus.pending),
        _entry(src: 'manual'),
      ]) {
        expect(journalEntriesEqual(base, [changed]), isFalse);
      }
    });

    test('every line field is compared, and so is the line count', () {
      final base = [_entry()];
      expect(
        journalEntriesEqual(base, [
          _entry(
            lines: const [
              JournalLine(ac: '1010', dr: 101),
              JournalLine(ac: '4010', cr: 100),
            ],
          ),
        ]),
        isFalse,
      );
      expect(
        journalEntriesEqual(base, [
          _entry(
            lines: const [
              JournalLine(ac: '1010', dr: 100),
              JournalLine(ac: '4010', cr: 101),
            ],
          ),
        ]),
        isFalse,
      );
      expect(
        journalEntriesEqual(base, [
          _entry(
            lines: const [
              JournalLine(ac: '1020', dr: 100),
              JournalLine(ac: '4010', cr: 100),
            ],
          ),
        ]),
        isFalse,
      );
      expect(
        journalEntriesEqual(base, [
          _entry(lines: const [JournalLine(ac: '1010', dr: 100)]),
        ]),
        isFalse,
      );
    });

    test('order matters, because the repository returns it sorted', () {
      final a = _entry(id: 'JE-1');
      final b = _entry(id: 'JE-2');
      expect(journalEntriesEqual([a, b], [b, a]), isFalse);
    });
  });

  group('accountsEqual', () {
    Account acct({int bal = 0, String name = 'Cash', String? note}) => Account(
      code: '1010',
      name: name,
      type: AccountType.asset,
      sub: 'Current',
      normal: AccountNormal.debit,
      bal: bal,
      note: note,
    );

    test('equal when every field matches', () {
      expect(accountsEqual([acct()], [acct()]), isTrue);
    });

    test('any field change is a change', () {
      expect(accountsEqual([acct()], [acct(bal: 1)]), isFalse);
      expect(accountsEqual([acct()], [acct(name: 'Till')]), isFalse);
      expect(accountsEqual([acct()], [acct(note: 'n')]), isFalse);
      expect(accountsEqual([acct()], [acct(), acct()]), isFalse);
    });
  });

  group('distinctUntilError', () {
    bool sameInt(int a, int b) => a == b;

    /// Every event [source] delivers, errors as `'error:<e>'` and the end as
    /// `'done'`.
    Future<List<Object>> events(Stream<int> source) {
      final seen = <Object>[];
      final done = Completer<List<Object>>();
      source
          .distinctUntilError(sameInt)
          .listen(
            seen.add,
            onError: (Object e) => seen.add('error:$e'),
            onDone: () {
              seen.add('done');
              done.complete(seen);
            },
          );
      return done.future;
    }

    test('drops consecutive equal values', () async {
      final c = StreamController<int>();
      final result = events(c.stream);
      for (final v in [1, 1, 2, 2, 2, 1]) {
        c.add(v);
      }
      await c.close();
      expect(await result, [1, 2, 1, 'done']);
    });

    test('a value equal to the one before an error is delivered', () async {
      final c = StreamController<int>();
      final result = events(c.stream);
      c
        ..add(1)
        ..addError('boom')
        ..add(1)
        ..add(1);
      await c.close();
      // Plain distinct would give [1, 'error:boom', 'done'] and leave a
      // provider stuck on the error.
      expect(await result, [1, 'error:boom', 1, 'done']);
    });

    test('forwards errors with their stack trace', () async {
      final c = StreamController<int>();
      final trace = StackTrace.current;
      final errors = <(Object, StackTrace)>[];
      final done = Completer<void>();
      c.stream
          .distinctUntilError(sameInt)
          .listen(
            (_) {},
            onError: (Object e, StackTrace s) => errors.add((e, s)),
            onDone: done.complete,
          );
      c
        ..addError('a', trace)
        ..addError('b', trace);
      await c.close();
      await done.future;
      expect(errors.map((e) => e.$1), ['a', 'b']);
      expect(errors.every((e) => identical(e.$2, trace)), isTrue);
    });

    test('cancelling the result cancels the source', () async {
      var cancelled = false;
      final c = StreamController<int>(onCancel: () => cancelled = true);
      final sub = c.stream.distinctUntilError(sameInt).listen((_) {});
      c.add(1);
      await sub.cancel();
      expect(cancelled, isTrue);
    });

    test('each listener of a broadcast stream starts fresh', () async {
      final c = StreamController<int>.broadcast();
      final out = c.stream.distinctUntilError(sameInt);
      final first = <int>[];
      final second = <int>[];
      out.listen(first.add);
      c.add(1);
      await Future<void>.delayed(Duration.zero);
      out.listen(second.add);
      c
        ..add(1)
        ..add(2);
      await c.close();
      expect(first, [1, 2]);
      expect(second, [1, 2]);
    });
  });
}
