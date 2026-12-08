import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// From this many rows up, [dittoRowsOffUi] parses them on another isolate.
/// Below it, spawning one costs more than it saves.
const int kOffUiDecodeMinRows = 200;

/// The most items [dittoRowsOffUi] fetches before it lets the UI isolate run.
const int kDittoFetchBatch = 250;

/// The longest [dittoRowsOffUi] fetches items before it lets the UI isolate
/// run, if [kDittoFetchBatch] is not reached first: about half a frame.
const Duration kDittoFetchSlice = Duration(milliseconds: 8);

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
/// Fetching the JSON is still FFI work on this isolate, one call per item
/// (Ditto runs the query itself on a background isolate). Fetching a whole
/// branch history or journal in one go held the UI isolate for 10 to 20
/// seconds on Windows tills, and the watchdog killed Books. So the items are
/// fetched in slices of at most [batch] items or [slice] of time, and the UI
/// isolate runs (draws a frame, answers the watchdog) between slices.
///
/// On the web (no isolates) and for small results it parses here, as before.
/// A result whose items carry no `jsonString` (a test double) is parsed here
/// from `value`.
///
/// [keep] drops rows the caller never needs, where the rows are parsed: on
/// the other isolate for a big result, so discarded rows are never copied
/// back. It must be a top-level or static function (it crosses isolates).
///
/// [yieldToUi] is how a slice hands the isolate back; tests count the calls.
Future<List<Map<String, dynamic>>> dittoRowsOffUi(
  dynamic queryResult, {
  int minRows = kOffUiDecodeMinRows,
  bool Function(Map<String, dynamic> row)? keep,
  int batch = kDittoFetchBatch,
  Duration slice = kDittoFetchSlice,
  Future<void> Function() yieldToUi = _nextEvent,
}) async {
  // Ditto's items are a lazy view over the result: nothing is fetched here.
  final items = queryResult.items as Iterable;
  if (kIsWeb || items.length < minRows) return _rowsHere(items, keep);
  final json = <String>[];
  try {
    final clock = Stopwatch()..start();
    var fetched = 0;
    for (final item in items) {
      json.add(item.jsonString as String);
      if (++fetched >= batch || clock.elapsed >= slice) {
        await yieldToUi();
        fetched = 0;
        clock.reset();
      }
    }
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

/// Lets the event loop run: a frame, input, the watchdog's ping.
Future<void> _nextEvent() => Future<void>.delayed(Duration.zero);

List<Map<String, dynamic>> _rowsHere(
  Iterable<dynamic> items,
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
