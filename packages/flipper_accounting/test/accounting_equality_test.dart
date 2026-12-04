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
      expect(journalEntriesEqual([_entry()], [_entry(), _entry(id: 'JE-2')]),
          isFalse);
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
}
