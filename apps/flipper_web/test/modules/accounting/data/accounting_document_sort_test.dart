import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flutter_test/flutter_test.dart';

AccountingDocument _doc(
  String id, {
  String who = 'Who',
  String date = '1 Nov 2026',
  String due = '30 Nov 2026',
  int total = 100,
  DocStatus status = DocStatus.sent,
}) => AccountingDocument(
  id: id,
  who: who,
  date: date,
  due: due,
  status: status,
  lines: const [],
  total: total,
);

List<String> _ids(List<AccountingDocument> docs) => [
  for (final d in docs) d.id,
];

void main() {
  group('parseDocDate', () {
    test('reads "d MMM y" and ISO, and rejects junk', () {
      expect(parseDocDate('2 Dec 2026'), DateTime(2026, 12, 2));
      expect(parseDocDate('2026-12-02'), DateTime(2026, 12, 2));
      expect(parseDocDate(''), isNull);
      expect(parseDocDate('soon'), isNull);
    });
  });

  group('sortDocuments', () {
    test('number sorts by value, so BILL-14 comes after BILL-2', () {
      final docs = [_doc('BILL-14'), _doc('BILL-2'), _doc('BILL-3')];
      expect(_ids(sortDocuments(docs, DocSortColumn.number, ascending: true)), [
        'BILL-2',
        'BILL-3',
        'BILL-14',
      ]);
    });

    test('date sorts by calendar date, not text', () {
      final docs = [
        _doc('A', date: '2 Dec 2026'),
        _doc('B', date: '30 Oct 2026'),
        _doc('C', date: '3 Nov 2026'),
      ];
      expect(_ids(sortDocuments(docs, DocSortColumn.date, ascending: true)), [
        'B',
        'C',
        'A',
      ]);
      expect(_ids(sortDocuments(docs, DocSortColumn.date, ascending: false)), [
        'A',
        'C',
        'B',
      ]);
    });

    test('due sorts by calendar date; a missing due date sorts first', () {
      final docs = [
        _doc('A', due: '2 Dec 2026'),
        _doc('B', due: ''),
        _doc('C', due: '3 Nov 2026'),
      ];
      expect(_ids(sortDocuments(docs, DocSortColumn.due, ascending: true)), [
        'B',
        'C',
        'A',
      ]);
    });

    test('equal rows keep their original order in both directions', () {
      final docs = [for (var i = 0; i < 6; i++) _doc('D$i', total: 5)];
      final want = _ids(docs);
      expect(
        _ids(sortDocuments(docs, DocSortColumn.amount, ascending: true)),
        want,
      );
      expect(
        _ids(sortDocuments(docs, DocSortColumn.amount, ascending: false)),
        want,
      );
    });

    test('party sorts case-insensitively; amount numerically', () {
      final docs = [
        _doc('A', who: 'beta', total: 20),
        _doc('B', who: 'Alpha', total: 100),
      ];
      expect(_ids(sortDocuments(docs, DocSortColumn.party, ascending: true)), [
        'B',
        'A',
      ]);
      expect(_ids(sortDocuments(docs, DocSortColumn.amount, ascending: true)), [
        'A',
        'B',
      ]);
    });

    test('an unreadable date sorts first, not into a crash', () {
      final docs = [_doc('A', date: '2 Dec 2026'), _doc('B', date: 'n/a')];
      expect(_ids(sortDocuments(docs, DocSortColumn.date, ascending: true)), [
        'B',
        'A',
      ]);
    });

    test('5,000 rows sort quickly', () {
      final docs = [
        for (var i = 0; i < 5000; i++) _doc('INV-$i', total: (i * 7919) % 1000),
      ];
      final sw = Stopwatch()..start();
      sortDocuments(docs, DocSortColumn.date, ascending: false);
      sortDocuments(docs, DocSortColumn.amount, ascending: true);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
  });

  group('tab counts and query', () {
    final docs = [
      _doc('INV-1', who: 'Acme'),
      _doc('INV-2', who: 'Acme', status: DocStatus.draft),
      _doc('INV-3', who: 'Zed', status: DocStatus.paid),
      _doc('INV-4', who: 'Zed', status: DocStatus.partiallyPaid),
      _doc('INV-5', who: 'Zed', status: DocStatus.overdue),
    ];

    test('counts every tab in one pass', () {
      final c = docTabCounts(docs);
      expect(c[DocTabFilter.all], 5);
      expect(c[DocTabFilter.draft], 1);
      expect(c[DocTabFilter.sent], 2); // sent + part-paid
      expect(c[DocTabFilter.overdue], 1);
      expect(c[DocTabFilter.paid], 1);
    });

    test('a bill nobody can call unpaid is only under All', () {
      const old = AccountingDocument(
        id: 'BILL-9',
        who: 'Old Supplier',
        date: '1 Jun 2026',
        due: '1 Jul 2026',
        status: DocStatus.sent,
        lines: [],
        purchaseId: 'p-old',
      );
      final c = docTabCounts([old, ...docs]);
      expect(c[DocTabFilter.all], 6);
      expect(c[DocTabFilter.sent], 2);
      // Still waiting for approval: a draft like any other.
      final waiting = docTabCounts([old.copyWith(status: DocStatus.draft)]);
      expect(waiting[DocTabFilter.draft], 1);
    });

    test('query matches number or party, any case', () {
      expect(docMatchesQuery(docs[0], 'acme'), isTrue);
      expect(docMatchesQuery(docs[0], 'inv-1'), isTrue);
      expect(docMatchesQuery(docs[0], 'zed'), isFalse);
      expect(docMatchesQuery(docs[0], ''), isTrue);
    });
  });
}
