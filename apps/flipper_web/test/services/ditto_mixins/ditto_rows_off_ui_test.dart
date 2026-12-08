import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flipper_web/services/ditto_mixins/ditto_rows_off_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// A Ditto query result item: its JSON, and the parsed value Ditto would
/// produce on this isolate.
class _Item {
  _Item(this.row) : jsonString = jsonEncode(row);
  final Map<String, dynamic> row;
  final String jsonString;
  var valueReads = 0;
  Map<String, dynamic> get value {
    valueReads++;
    return row;
  }
}

/// An item that reports each JSON fetch.
class _CountedItem {
  _CountedItem(this.row, this.onFetch);
  final Map<String, dynamic> row;
  final void Function() onFetch;
  String get jsonString {
    onFetch();
    return jsonEncode(row);
  }
}

/// A test double without `jsonString`.
class _BareItem {
  _BareItem(this.value);
  final Map<String, dynamic> value;
}

class _Result {
  _Result(this.items);
  final List<dynamic> items;
}

List<Map<String, dynamic>> _rows(int n) => [
  for (var i = 0; i < n; i++)
    {
      '_id': 't$i',
      'subTotal': i * 100,
      'nested': {
        'list': [1, 2, i],
      },
    },
];

/// Keeps rows with an even `subTotal`. Top-level, so it can cross isolates.
bool _even(Map<String, dynamic> row) => (row['subTotal'] as int).isEven;

List<Map<String, dynamic>> _evenRows(int n) => _rows(n).where(_even).toList();

void main() {
  test('a large result is parsed from JSON, never through `value`', () async {
    final items = [for (final r in _rows(kOffUiDecodeMinRows)) _Item(r)];
    final rows = await dittoRowsOffUi(_Result(items));

    expect(rows, _rows(kOffUiDecodeMinRows));
    expect(items.every((i) => i.valueReads == 0), isTrue);
    // Mutable, like the rows read on this isolate.
    rows.first['extra'] = true;
  });

  test('a small result is read here, from `value`', () async {
    final items = [for (final r in _rows(3)) _Item(r)];
    final rows = await dittoRowsOffUi(_Result(items));

    expect(rows, _rows(3));
    expect(items.every((i) => i.valueReads == 1), isTrue);
  });

  test('the threshold can be lowered', () async {
    final items = [for (final r in _rows(2)) _Item(r)];
    final rows = await dittoRowsOffUi(_Result(items), minRows: 1);

    expect(rows, _rows(2));
    expect(items.every((i) => i.valueReads == 0), isTrue);
  });

  test('items without JSON are read from `value`', () async {
    final rows = await dittoRowsOffUi(
      _Result([for (final r in _rows(3)) _BareItem(r)]),
      minRows: 1,
    );
    expect(rows, _rows(3));
  });

  group('fetching a big result', () {
    /// Items fetched since the UI isolate last ran.
    var sinceYield = 0;
    var mostBetweenYields = 0;

    /// An item that counts JSON fetches between yields.
    dynamic counted(Map<String, dynamic> row) => _CountedItem(row, () {
      sinceYield++;
      if (sinceYield > mostBetweenYields) mostBetweenYields = sinceYield;
    });

    setUp(() {
      sinceYield = 0;
      mostBetweenYields = 0;
    });

    test('lets the UI isolate run after every batch', () async {
      const n = 4 * kDittoFetchBatch + 10;
      var yields = 0;
      final rows = await dittoRowsOffUi(
        _Result([for (final r in _rows(n)) counted(r)]),
        // Never the time limit: only the batch decides here.
        slice: const Duration(days: 1),
        yieldToUi: () async {
          yields++;
          sinceYield = 0;
        },
      );

      expect(rows, _rows(n));
      expect(yields, 4);
      expect(mostBetweenYields, kDittoFetchBatch);
    });

    test('lets the UI isolate run once a slice of time is used', () async {
      var yields = 0;
      final rows = await dittoRowsOffUi(
        _Result([for (final r in _rows(5)) counted(r)]),
        minRows: 1,
        // Every fetch uses up the slice.
        slice: Duration.zero,
        yieldToUi: () async {
          yields++;
          sinceYield = 0;
        },
      );

      expect(rows, _rows(5));
      expect(yields, 5);
      expect(mostBetweenYields, 1);
    });

    test('by default hands the isolate to the event loop', () async {
      // A timer queued before the read runs while it is still fetching.
      var timerRan = false;
      var timerRanMidRead = false;
      Timer.run(() => timerRan = true);
      final items = [
        for (final r in _rows(3))
          _CountedItem(r, () {
            if (timerRan) timerRanMidRead = true;
          }),
      ];
      final rows = await dittoRowsOffUi(_Result(items), minRows: 1, batch: 1);

      expect(rows, _rows(3));
      expect(timerRanMidRead, isTrue);
    });
  });

  test('an empty result is empty', () async {
    expect(await dittoRowsOffUi(_Result(const [])), isEmpty);
  });

  test('parseDittoJsonRows parses each item', () {
    expect(parseDittoJsonRows(['{"_id":"a"}', '{"_id":"b","n":1}']), [
      {'_id': 'a'},
      {'_id': 'b', 'n': 1},
    ]);
  });

  group('keep', () {
    test('drops rows from a small result read here', () async {
      final rows = await dittoRowsOffUi(
        _Result([for (final r in _rows(5)) _Item(r)]),
        keep: _even,
      );
      expect(rows, _evenRows(5));
    });

    test('drops rows on the other isolate for a large result', () async {
      final items = [for (final r in _rows(kOffUiDecodeMinRows)) _Item(r)];
      final rows = await dittoRowsOffUi(_Result(items), keep: _even);

      expect(rows, _evenRows(kOffUiDecodeMinRows));
      expect(items.every((i) => i.valueReads == 0), isTrue);
    });

    test('drops rows from items without JSON', () async {
      final rows = await dittoRowsOffUi(
        _Result([for (final r in _rows(4)) _BareItem(r)]),
        minRows: 1,
        keep: _even,
      );
      expect(rows, _evenRows(4));
    });

    test('parses here when the other isolate cannot be used', () async {
      // A port cannot be sent to another isolate, so a filter holding one
      // makes Isolate.run fail; the rows must still come back.
      final port = ReceivePort();
      addTearDown(port.close);
      bool holdsPort(Map<String, dynamic> row) =>
          port.hashCode != 0 && _even(row);

      final items = [for (final r in _rows(4)) _Item(r)];
      final rows = await dittoRowsOffUi(
        _Result(items),
        minRows: 1,
        keep: holdsPort,
      );

      expect(rows, _evenRows(4));
      expect(items.every((i) => i.valueReads == 0), isTrue);
    });

    test('parseDittoJsonRows keeps only accepted rows', () {
      expect(
        parseDittoJsonRows([
          '{"_id":"a","subTotal":1}',
          '{"_id":"b","subTotal":2}',
        ], keep: _even),
        [
          {'_id': 'b', 'subTotal': 2},
        ],
      );
    });
  });
}
