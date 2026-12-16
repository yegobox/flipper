import 'package:flipper_models/helpers/receipt_copy_repair.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory rows and lines, standing in for Ditto.
class _FakeStore implements ReceiptCopyRepairStore {
  final rows = <String, Map<String, dynamic>>{};
  final lines = <String, List<double>>{};
  final pageLimits = <int>[];
  var writes = 0;

  void addRow(
    String id,
    num subTotal, {
    String type = 'CS',
    String? originalId,
    String? exchangeId,
    List<double> lineAmounts = const [],
    String branchId = 'b1',
  }) {
    rows[id] = {
      'branchId': branchId,
      'receiptType': type,
      'subTotal': subTotal,
      'originalTransactionId': originalId,
      'exchangeId': exchangeId,
    };
    lines[id] = [...lineAmounts];
  }

  @override
  Future<List<ReceiptCopyRow>> copyRows({
    required String branchId,
    String? afterId,
    required int limit,
  }) async {
    pageLimits.add(limit);
    final ids =
        rows.keys
            .where(
              (id) =>
                  rows[id]!['branchId'] == branchId &&
                  receiptCopyRowTypes.contains(rows[id]!['receiptType']) &&
                  (afterId == null || id.compareTo(afterId) > 0),
            )
            .toList()
          ..sort();
    return [
      for (final id in ids.take(limit))
        (
          id: id,
          receiptType: rows[id]!['receiptType'] as String,
          subTotal: rows[id]!['subTotal'] as num,
          originalId: rows[id]!['originalTransactionId'] as String?,
          exchangeId: rows[id]!['exchangeId'] as String?,
        ),
    ];
  }

  @override
  Future<Map<String, double>> linesTotals(List<String> ids) async {
    return {
      for (final id in ids)
        if ((lines[id] ?? const []).isNotEmpty)
          id: lines[id]!.fold(0.0, (a, b) => a + b),
    };
  }

  @override
  Future<Map<String, num>> subTotals(List<String> ids) async => {
    for (final id in ids)
      if (rows[id] != null) id: rows[id]!['subTotal'] as num,
  };

  @override
  Future<bool> setSubTotal(
    String id, {
    required num from,
    required double to,
    required String updatedAt,
  }) async {
    if (rows[id]?['subTotal'] != from) return false;
    rows[id]!['subTotal'] = to;
    writes++;
    return true;
  }
}

Future<ReceiptCopyRepairResult> _run(
  _FakeStore store, {
  bool write = true,
  int pageSize = 200,
  void Function()? whileSettling,
}) => runReceiptCopyRepair(
  store,
  branchId: 'b1',
  write: write,
  pageSize: pageSize,
  settle: () async => whileSettling?.call(),
  yieldToUi: () async {},
);

// flutter test test/receipt_copy_repair_test.dart

void main() {
  group('fixedReceiptCopySubTotal', () {
    test('a copy saved at twice its sale goes back to the sale', () {
      // The copy: 32,000 set, then 32,000 of lines added again.
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 64000,
          linesTotal: 32000,
          originalSubTotal: 32000,
        ),
        32000,
      );
    });

    test('a doubled refund with its sale on the till is repaired', () {
      // The refund: 40,000 set, then 40,000 of lines.
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 80000,
          linesTotal: 40000,
          originalSubTotal: 40000,
        ),
        40000,
      );
    });

    test(
      'a sale whose total differs from its lines is matched on the sale',
      () {
        // Sale 30,000 after a discount on 32,000 of lines: 30,000 + 32,000.
        expect(
          fixedReceiptCopySubTotal(
            subTotal: 62000,
            linesTotal: 32000,
            originalSubTotal: 30000,
          ),
          30000,
        );
      },
    );

    test('a row already repaired, on any till, is left alone', () {
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 32000,
          linesTotal: 32000,
          originalSubTotal: 32000,
        ),
        isNull,
      );
    });

    test('a correct refund with half its lines synced is left alone', () {
      // Reads its sale's 20,000; only one of its two 10,000 lines is here.
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 20000,
          linesTotal: 10000,
          originalSubTotal: 20000,
        ),
        isNull,
      );
    });

    test('nothing is repaired without its sale', () {
      // A correct copy with half its lines synced and its sale not on this
      // till looks exactly like a doubled one.
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 20000,
          linesTotal: 10000,
          originalSubTotal: null,
        ),
        isNull,
      );
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 64000,
          linesTotal: 32000,
          originalSubTotal: 0,
        ),
        isNull,
      );
    });

    test('rows without the doubling signature are left alone', () {
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 50000,
          linesTotal: 32000,
          originalSubTotal: 32000,
        ),
        isNull,
      );
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 64000,
          linesTotal: 0,
          originalSubTotal: 32000,
        ),
        isNull,
      );
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 0,
          linesTotal: 32000,
          originalSubTotal: 32000,
        ),
        isNull,
      );
    });

    test('rounding of a few francs still matches', () {
      expect(
        fixedReceiptCopySubTotal(
          subTotal: 64000.5,
          linesTotal: 32000,
          originalSubTotal: 32000.5,
        ),
        32000.5,
      );
    });
  });

  group('runReceiptCopyRepair', () {
    test('repairs doubled copies and refunds, leaves the rest alone', () async {
      final store = _FakeStore()
        ..addRow('sale', 32000, type: 'NS', lineAmounts: [32000])
        ..addRow('cs', 64000, originalId: 'sale', lineAmounts: [32000])
        ..addRow('sale2', 40000, type: 'NS', lineAmounts: [40000])
        ..addRow(
          'nr',
          80000,
          type: 'NR',
          originalId: 'sale2',
          lineAmounts: [40000],
        )
        ..addRow('ok', 32000, originalId: 'sale', lineAmounts: [32000])
        // A correct refund with half its lines synced.
        ..addRow(
          'nr-half',
          32000,
          type: 'NR',
          originalId: 'sale',
          lineAmounts: [16000],
        )
        ..addRow(
          'exchange',
          64000,
          type: 'NR',
          exchangeId: 'x1',
          lineAmounts: [32000],
        );

      final result = await _run(store);

      expect(result.doubled, 2);
      expect(result.fixed, 2);
      expect(store.rows['cs']!['subTotal'], 32000);
      expect(store.rows['nr']!['subTotal'], 40000);
      expect(store.rows['ok']!['subTotal'], 32000);
      expect(store.rows['nr-half']!['subTotal'], 32000);
      expect(store.rows['exchange']!['subTotal'], 64000);
      expect(store.rows['sale']!['subTotal'], 32000);
    });

    test('a row that syncs in after the first run is repaired on the next, '
        'and rerunning never corrects a row twice', () async {
      final store = _FakeStore()
        ..addRow('sale', 32000, type: 'NS', lineAmounts: [32000])
        ..addRow('cs1', 64000, originalId: 'sale', lineAmounts: [32000]);

      expect((await _run(store)).fixed, 1);
      expect(store.rows['cs1']!['subTotal'], 32000);

      // A copy made on a till still on the old build arrives later.
      store.addRow('cs2', 64000, originalId: 'sale', lineAmounts: [32000]);

      final second = await _run(store);
      expect(second.doubled, 1);
      expect(second.fixed, 1);
      expect(store.rows['cs1']!['subTotal'], 32000);
      expect(store.rows['cs2']!['subTotal'], 32000);

      final third = await _run(store);
      expect(third.doubled, 0);
      expect(store.writes, 2);
    });

    test('reads the rows a page at a time and still covers all of them', () {
      final store = _FakeStore()
        ..addRow('sale', 1000, type: 'NS', lineAmounts: [1000]);
      for (var i = 0; i < 7; i++) {
        store.addRow('cs$i', 2000, originalId: 'sale', lineAmounts: [1000]);
      }

      return _run(store, pageSize: 3).then((result) {
        expect(store.pageLimits, everyElement(3));
        expect(store.pageLimits.length, greaterThanOrEqualTo(3));
        expect(result.rows, 7);
        expect(result.fixed, 7);
      });
    });

    test('a dry run counts and writes nothing', () async {
      final store = _FakeStore()
        ..addRow('sale', 32000, type: 'NS', lineAmounts: [32000])
        ..addRow('cs', 64000, originalId: 'sale', lineAmounts: [32000]);

      final result = await _run(store, write: false);

      expect(result.doubled, 1);
      expect(result.fixed, 0);
      expect(store.rows['cs']!['subTotal'], 64000);
    });

    test('a row whose lines are still arriving is left for the next run', () {
      // A correct copy whose second line has not synced yet reads as
      // twice its lines; the copy guard keeps it when its sale is known.
      final store = _FakeStore()
        ..addRow('sale', 32000, type: 'NS', lineAmounts: [16000, 16000])
        ..addRow('cs', 32000, originalId: 'sale', lineAmounts: [16000])
        // A doubled refund whose second line lands while the repair
        // settles: it no longer matches what was read, so it waits.
        ..addRow('sale2', 10000, type: 'NS', lineAmounts: [10000])
        ..addRow(
          'nr',
          20000,
          type: 'NR',
          originalId: 'sale2',
          lineAmounts: [10000],
        );

      return _run(
        store,
        whileSettling: () => store.lines['nr']!.add(5000),
      ).then((result) {
        expect(result.fixed, 0);
        expect(result.unsettled, 1);
        expect(store.rows['cs']!['subTotal'], 32000);
        expect(store.rows['nr']!['subTotal'], 20000);
      });
    });

    test('a row another till repaired meanwhile is not written', () async {
      final store = _FakeStore()
        ..addRow('sale', 32000, type: 'NS', lineAmounts: [32000])
        ..addRow('cs', 64000, originalId: 'sale', lineAmounts: [32000]);

      final result = await _run(
        store,
        whileSettling: () => store.rows['cs']!['subTotal'] = 32000,
      );

      expect(result.fixed, 0);
      expect(store.writes, 0);
      expect(store.rows['cs']!['subTotal'], 32000);
    });

    test('a row whose sale is not on this till is never written', () async {
      final store = _FakeStore()
        // Its sale never synced here, or was never linked.
        ..addRow('cs', 64000, originalId: 'elsewhere', lineAmounts: [32000])
        ..addRow('nr', 20000, type: 'NR', lineAmounts: [10000])
        // Not doubled-looking either: not counted.
        ..addRow('cr', 50000, type: 'CR', lineAmounts: [32000]);

      final dry = await _run(store, write: false);
      final result = await _run(store);

      expect(dry.unverified, 2);
      expect(result.unverified, 2);
      expect(result.doubled, 0);
      expect(store.writes, 0);
      expect(store.rows['cs']!['subTotal'], 64000);
      expect(store.rows['nr']!['subTotal'], 20000);
    });
  });
}
