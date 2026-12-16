import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Receipt rows TaxController saves as a new transaction with the sale's lines
/// copied onto it: copies (CS, CR) and refunds (NR, TR).
const receiptCopyRowTypes = ['CS', 'CR', 'NR', 'TR'];

/// PostHog flag that lets [repairDoubledReceiptCopiesOnce] write. Without it
/// the sweep only counts and reports, so the scale is known first.
const repairDoubledReceiptCopiesFlag = 'repair-doubled-receipt-copies';

/// The subTotal a copy or refund row should have, or null to leave it alone.
///
/// Until the fix that shipped with this repair, TaxController created the row
/// with the sale's full subTotal and then added each copied line, and adding a
/// line also adds its amount to the row: the row was saved at the sale plus
/// its lines. [linesTotal] is that added amount (each line's `totAmt`, else
/// price × qty, exactly what was added). A row is repaired only when it carries
/// that signature: twice its lines, or its sale's own total plus its lines.
/// A row already repaired (on this till or another) carries neither and is left
/// alone, so the repair can run on every till.
double? fixedReceiptCopySubTotal({
  required double subTotal,
  required double linesTotal,
  double? originalSubTotal,
}) {
  if (linesTotal <= 0 || subTotal <= 0) return null;
  const tolerance = 1.0;
  final fixed = subTotal - linesTotal;
  if ((subTotal - 2 * linesTotal).abs() <= tolerance) return fixed;
  if (originalSubTotal != null &&
      originalSubTotal > 0 &&
      (fixed - originalSubTotal).abs() <= tolerance) {
    return fixed;
  }
  return null;
}

/// Brings copy and refund rows saved at twice the sale back to the sale's
/// amount, once per branch on this till. See [fixedReceiptCopySubTotal].
///
/// Runs in the background well after startup and never competes with the
/// till: Ditto shares the UI isolate, so it reads and writes in small chunks
/// and yields between them ([_yieldToUi]). A dry run repeats at most once a
/// day; once it has written, it never runs again on this branch. Without the
/// [repairDoubledReceiptCopiesFlag] flag it only counts and reports (counts,
/// never names or amounts) and writes nothing.
Future<void> repairDoubledReceiptCopiesOnce() async {
  try {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final doneKey = 'doubled_receipt_copy_repair_v1_$branchId';
    if (prefs.getBool(doneKey) == true) return;

    final ditto = DittoService.instance.dittoInstance;
    if (ditto == null) return;

    final write = await ProxyService.productAnalytics
        .isFeatureEnabled(repairDoubledReceiptCopiesFlag)
        .timeout(const Duration(seconds: 5), onTimeout: () => false)
        .catchError((_) => false);

    // A dry run (flag off) repeats at most once a day; turning the flag on
    // writes at the next start.
    if (!write) {
      final lastRunKey = '${doneKey}_last_dry_run';
      final lastRun = prefs.getInt(lastRunKey) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs - lastRun < const Duration(hours: 24).inMilliseconds) return;
      await prefs.setInt(lastRunKey, nowMs);
    }
    final watch = Stopwatch()..start();

    final typeArgs = {
      for (var i = 0; i < receiptCopyRowTypes.length; i++)
        'rt$i': receiptCopyRowTypes[i],
    };
    final typeClause = typeArgs.keys
        .map((k) => 'receiptType = :$k')
        .join(' OR ');
    final rowsResult = await ditto.store.execute(
      'SELECT _id, subTotal, exchangeId, originalTransactionId FROM transactions '
      'WHERE branchId = :branchId AND ($typeClause)',
      arguments: {'branchId': branchId, ...typeArgs},
    );

    final rows = <({String id, double subTotal, String? originalId})>[];
    for (final item in rowsResult.items) {
      final data = Map<String, dynamic>.from(item.value);
      final exchangeId = data['exchangeId']?.toString() ?? '';
      // Exchange returns write their lines before their row: never doubled.
      if (exchangeId.isNotEmpty) continue;
      final id = data['_id']?.toString() ?? '';
      if (id.isEmpty) continue;
      rows.add((
        id: id,
        subTotal: (data['subTotal'] as num?)?.toDouble() ?? 0,
        originalId: data['originalTransactionId']?.toString(),
      ));
    }

    final linesTotal = await _sumBy(
      ditto,
      ids: [for (final r in rows) r.id],
      dql:
          'SELECT transactionId, totAmt, price, qty FROM transaction_items '
          'WHERE transactionId IN',
      keyField: 'transactionId',
      value: (d) =>
          (d['totAmt'] as num?)?.toDouble() ??
          ((d['price'] as num?)?.toDouble() ?? 0) *
              ((d['qty'] as num?)?.toDouble() ?? 0),
    );
    final originals = await _sumBy(
      ditto,
      ids: {
        for (final r in rows)
          if (r.originalId != null && r.originalId!.isNotEmpty) r.originalId!,
      }.toList(),
      dql: 'SELECT _id, subTotal FROM transactions WHERE _id IN',
      keyField: '_id',
      value: (d) => (d['subTotal'] as num?)?.toDouble() ?? 0,
    );

    var doubled = 0;
    var fixed = 0;
    final now = DateTime.now().toUtc().toIso8601String();
    for (final r in rows) {
      final target = fixedReceiptCopySubTotal(
        subTotal: r.subTotal,
        linesTotal: linesTotal[r.id] ?? 0,
        originalSubTotal: r.originalId == null ? null : originals[r.originalId],
      );
      if (target == null) continue;
      doubled++;
      if (!write) continue;
      await ditto.store.execute(
        'UPDATE transactions SET subTotal = :subTotal, updatedAt = :updatedAt '
        'WHERE _id = :id',
        arguments: {'subTotal': target, 'updatedAt': now, 'id': r.id},
      );
      fixed++;
      if (fixed % 25 == 0) await _yieldToUi();
    }
    watch.stop();

    if (write) await prefs.setBool(doneKey, true);
    talker.info(
      'repairDoubledReceiptCopies: ${rows.length} copy/refund rows, '
      '$doubled doubled, $fixed fixed (write=$write) '
      'in ${watch.elapsedMilliseconds}ms',
    );
    // A dry run reports again only when its count changes.
    final reportedKey = '${doneKey}_reported';
    final reported = '${write ? 'write' : 'dry_run'}:$doubled';
    if (prefs.getString(reportedKey) == reported) return;
    await prefs.setString(reportedKey, reported);
    unawaited(
      ProxyService.productAnalytics
          .track(
            'receipt_copy_repair',
            properties: {
              'mode': write ? 'write' : 'dry_run',
              'rows': rows.length,
              'doubled': doubled,
              'fixed': fixed,
              'ms': watch.elapsedMilliseconds,
            },
          )
          .catchError((_) {}),
    );
  } catch (e, s) {
    // A failed sweep is retried at the next start; it must never affect one.
    talker.error('repairDoubledReceiptCopies: $e', s);
  }
}

/// Sums [value] per [keyField] for rows whose key is in [ids], in chunks.
Future<Map<String, double>> _sumBy(
  Ditto ditto, {
  required List<String> ids,
  required String dql,
  required String keyField,
  required double Function(Map<String, dynamic>) value,
}) async {
  final out = <String, double>{};
  const chunk = 200;
  for (var i = 0; i < ids.length; i += chunk) {
    final part = ids.sublist(
      i,
      i + chunk > ids.length ? ids.length : i + chunk,
    );
    final args = {for (var j = 0; j < part.length; j++) 'k$j': part[j]};
    final result = await ditto.store.execute(
      '$dql (${args.keys.map((k) => ':$k').join(', ')})',
      arguments: args,
    );
    for (final item in result.items) {
      final data = Map<String, dynamic>.from(item.value);
      final key = data[keyField]?.toString();
      if (key == null) continue;
      out[key] = (out[key] ?? 0) + value(data);
    }
    await _yieldToUi();
  }
  return out;
}

/// Lets frames and taps run between chunks: Ditto shares the UI isolate.
Future<void> _yieldToUi() =>
    Future<void>.delayed(const Duration(milliseconds: 16));
