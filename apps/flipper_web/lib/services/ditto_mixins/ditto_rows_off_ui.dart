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
Future<List<Map<String, dynamic>>> dittoRowsOffUi(
  dynamic queryResult, {
  int minRows = kOffUiDecodeMinRows,
}) async {
  final items = (queryResult.items as Iterable).toList(growable: false);
  if (kIsWeb || items.length < minRows) return _rowsHere(items);
  final List<String> json;
  try {
    json = [for (final item in items) item.jsonString as String];
  } on NoSuchMethodError {
    return _rowsHere(items);
  }
  return _parseElsewhere(json);
}

List<Map<String, dynamic>> _rowsHere(List<dynamic> items) => [
  for (final item in items) Map<String, dynamic>.from(item.value as Map),
];

/// Only [json] crosses to the other isolate: never a Ditto handle.
Future<List<Map<String, dynamic>>> _parseElsewhere(List<String> json) =>
    Isolate.run(() => parseDittoJsonRows(json), debugName: 'ditto-rows');

/// Parses each item's JSON into a row.
@visibleForTesting
List<Map<String, dynamic>> parseDittoJsonRows(List<String> json) => [
  for (final s in json) jsonDecode(s) as Map<String, dynamic>,
];
