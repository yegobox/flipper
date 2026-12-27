import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/bank_rec_matching.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_statement_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bankRecJournalDateRange uses statement period with buffer', () {
    // This year: a statement older than last year is read as this year's.
    final year = DateTime.now().year;
    final meta = ParsedStatement(
      periodStart: '$year-05-01',
      periodEnd: '$year-06-10',
    );
    final (start, end) = bankRecJournalDateRange(meta);
    expect(start, DateTime(year, 4, 1));
    expect(end, DateTime(year, 7, 10));
  });

  test('correctStatementYear fixes AI year drift', () {
    final now = DateTime(2026, 6, 10);
    expect(
      correctStatementYear(DateTime(2024, 5, 1), now),
      DateTime(2026, 5, 1),
    );
    expect(
      correctStatementYear(DateTime(2025, 12, 1), now),
      DateTime(2025, 12, 1),
    );
  });

  test('money accounts go by the name the user knows', () {
    expect(
      [
        for (final code in ['1010', '1020', '1030', '1021', '1031', '1999'])
          liquidAccountLabel(code),
      ],
      ['Cash', 'Bank', 'Mobile money', 'BK', 'MTN MoMo', '1999'],
    );
  });

  test('findBankMatchCandidates prefers bank then liquid fallbacks', () {
    const line = BankLine(
      date: 'May 7',
      desc: 'Transfer',
      amt: 7000,
      matched: false,
    );
    final journal = [
      JournalEntry(
        id: 'JE-BANK',
        date: 'May 7',
        memo: 'Bank sale',
        ref: 'r1',
        status: JournalStatus.posted,
        src: 'POS',
        lines: [
          JournalLine(ac: '1020', dr: 7000),
          JournalLine(ac: '4010', cr: 7000),
        ],
      ),
      JournalEntry(
        id: 'JE-MOMO',
        date: 'May 7',
        memo: 'MoMo sale',
        ref: 'r2',
        status: JournalStatus.posted,
        src: 'POS',
        lines: [
          JournalLine(ac: '1030', dr: 7000),
          JournalLine(ac: '4010', cr: 7000),
        ],
      ),
    ];

    final bankMatch = findBankMatchCandidates(journal: journal, line: line);
    expect(bankMatch, hasLength(1));
    expect(bankMatch.first.entry.id, 'JE-BANK');
    expect(bankMatch.first.accountCode, '1020');

    final momoOnly = findBankMatchCandidates(journal: [journal[1]], line: line);
    expect(momoOnly.single.accountCode, '1030');
  });

  test('an entry made from a bank line is dated with its year', () {
    String dated(String date, {String? iso, String? source, DateTime? now}) =>
        bankLineEntryDate(
          BankLine(
            date: date,
            desc: 'Fee',
            amt: -300,
            matched: false,
            isoDate: iso,
            source: source,
          ),
          now ?? DateTime(2026, 12, 27),
        );
    expect(dated('Nov 28', iso: '2025-11-28', source: 'sms'), '2025-11-28');
    // A statement's year is misread, or not stored.
    expect(dated('Nov 28', iso: '2024-11-28'), '2026-11-28');
    expect(dated('Nov 28', iso: '1970-11-28'), '2026-11-28');
    expect(dated('Dec 28'), '2026-12-28');
    expect(dated('Dec 28', now: DateTime(2027, 1, 5)), '2026-12-28');
    expect(dated('?'), '?');
  });

  test('a line imported again with other words is offered its entry', () {
    const entry = JournalEntry(
      id: 'JE-1',
      date: 'May 7',
      memo: 'Transfer',
      ref: 'JE-1',
      status: JournalStatus.posted,
      src: 'Bank rec',
      lines: [
        JournalLine(ac: '6000', dr: 5000),
        JournalLine(ac: '1020', cr: 5000),
      ],
    );
    bool offered(String date, String desc) => findBankMatchCandidates(
      journal: [entry],
      line: BankLine(date: date, desc: desc, amt: -5000, matched: false),
      otherLines: const [
        BankLine(
          date: 'May 7',
          desc: 'TRANSFER JANE',
          amt: -5000,
          matched: true,
          je: 'JE-1',
        ),
      ],
    ).isNotEmpty;

    expect(offered('May 7', 'Transfer Jane'), isTrue);
    // A bank can date the money days after its SMS.
    expect(offered('May 10', 'Transfer Jane'), isTrue);
    // The same words are another payment of the same amount.
    expect(offered('May 7', 'TRANSFER JANE'), isFalse);
    expect(offered('Jun 7', 'TRANSFER JANE'), isFalse);
  });

  test('an entry another line is matched to is not offered again', () {
    JournalEntry fee(String number, String uuid) => JournalEntry(
      id: number,
      uuid: uuid,
      date: 'May 7',
      memo: 'Fee',
      ref: number,
      status: JournalStatus.posted,
      src: 'Bank rec',
      lines: const [
        JournalLine(ac: '6000', dr: 300),
        JournalLine(ac: '1020', cr: 300),
      ],
    );
    BankLine line({bool matched = false, String? je, int amt = -300}) =>
        BankLine(
          date: 'May 7',
          desc: 'Fee',
          amt: amt,
          matched: matched,
          je: je,
        );
    List<String?> offered(
      List<JournalEntry> journal,
      List<BankLine> otherLines,
    ) => [
      for (final c in findBankMatchCandidates(
        journal: journal,
        line: line(),
        otherLines: otherLines,
      ))
        c.entry.uuid,
    ];

    final journal = [fee('ADJ-1', 'a'), fee('ADJ-2', 'b')];
    expect(offered(journal, const []), ['a', 'b']);
    expect(offered(journal, [line(matched: true, je: 'ADJ-1')]), ['b']);
    // An open line, or one of another amount, takes nothing.
    expect(
      offered(journal, [
        line(je: 'ADJ-1'),
        line(matched: true),
        line(matched: true, je: 'ADJ-1', amt: -500),
      ]),
      ['a', 'b'],
    );
    // Two entries with one number: one matched line takes one of them.
    expect(
      offered(
        [fee('JE-1', 'a'), fee('JE-1', 'b')],
        [line(matched: true, je: 'JE-1')],
      ),
      ['b'],
    );
  });
}
