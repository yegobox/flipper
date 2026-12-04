import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// From this many rows up, [dittoRowsOffUi] parses them on another isolate.
/// Below it, spawning one costs more than it saves.
const int kOffUiDecodeMinRows = 200;

/// The rows of a Ditto query result, parsed off the UI isolate when there are
/// many.
///
/// A Ditto item's `value` is its JSON fetched over FFI and then `jsonDecode`d
/// on the calling isolate. Books reads every finalized sale of the branch and
/// the business's whole journal, so on a till with a long history each
/// refresh parsed tens of thousands of documents on the UI thread. Here only
/// the JSON strings are fetched on this isolate; parsing them runs on a
/// short-lived one, and the parsed rows come back without being copied.
///
/// On the web (no isolates) and for small results it parses here, as before.
/// A result whose items carry no `jsonString` (a test double) is parsed here
/// from `value`.
///
/// [keep] drops rows the caller never needs, where the rows are parsed: on
/// the other isolate for a big result, so discarded rows are never copied
/// back. It must be a top-level or static function (it crosses isolates).
Future<List<Map<String, dynamic>>> dittoRowsOffUi(
  dynamic queryResult, {
  int minRows = kOffUiDecodeMinRows,
  bool Function(Map<String, dynamic> row)? keep,
}) async {
  final items = (queryResult.items as Iterable).toList(growable: false);
  if (kIsWeb || items.length < minRows) return _rowsHere(items, keep);
  final List<String> json;
  try {
    json = [for (final item in items) item.jsonString as String];
  } on NoSuchMethodError {
    return _rowsHere(items, keep);
  }
  try {
    return await _parseElsewhere(json, keep);
  } catch (_) {
    // No isolate to be had (or it died): parse here rather than show nothing.
    return parseDittoJsonRows(json, keep: keep);
  }
}

List<Map<String, dynamic>> _rowsHere(
  List<dynamic> items,
  bool Function(Map<String, dynamic> row)? keep,
) {
  final rows = [
    for (final item in items) Map<String, dynamic>.from(item.value as Map),
  ];
  return keep == null ? rows : rows.where(keep).toList();
}

/// Only [json] crosses to the other isolate: never a Ditto handle.
Future<List<Map<String, dynamic>>> _parseElsewhere(
  List<String> json,
  bool Function(Map<String, dynamic> row)? keep,
) => Isolate.run(
  () => parseDittoJsonRows(json, keep: keep),
  debugName: 'ditto-rows',
);

/// Parses each item's JSON into a row, keeping those [keep] accepts.
@visibleForTesting
List<Map<String, dynamic>> parseDittoJsonRows(
  List<String> json, {
  bool Function(Map<String, dynamic> row)? keep,
}) {
  final rows = <Map<String, dynamic>>[];
  for (final s in json) {
    final row = jsonDecode(s) as Map<String, dynamic>;
    if (keep == null || keep(row)) rows.add(row);
  }
  return rows;
}
