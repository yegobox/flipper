import 'dart:convert';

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

  test('an empty result is empty', () async {
    expect(await dittoRowsOffUi(_Result(const [])), isEmpty);
  });

  test('parseDittoJsonRows parses each item', () {
    expect(parseDittoJsonRows(['{"_id":"a"}', '{"_id":"b","n":1}']), [
      {'_id': 'a'},
      {'_id': 'b', 'n': 1},
    ]);
  });
}
