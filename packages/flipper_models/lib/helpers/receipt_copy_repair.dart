import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Receipt rows TaxController saves as a new transaction with the sale's lines
/// copied onto it: copies (CS, CR) and refunds (NR, TR).
const receiptCopyRowTypes = ['CS', 'CR', 'NR', 'TR'];

/// PostHog flag that lets [repairDoubledReceiptCopies] write. Without it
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
/// alone, so the repair can run again and again on every till.
///
/// Nothing is repaired without its sale ([originalSubTotal]):
/// - A correct copy or refund reads exactly its sale's total. Copies and full
///   refunds copy every line, and EBM partial refunds are refused. Such a row
///   is left alone, even when only some of its lines have synced so far and
///   they happen to add up to half of it.
/// - Without the sale on this till, a correct row with half its lines synced
///   looks the same as a doubled one, so it is left alone too (the sweep
///   counts it as unverified). A doubled row whose sale is here always
///   matches: its sale's total plus its lines.
double? fixedReceiptCopySubTotal({
  required double subTotal,
  required double linesTotal,
  required double? originalSubTotal,
}) {
  if (linesTotal <= 0 || subTotal <= 0) return null;
  if (originalSubTotal == null || originalSubTotal <= 0) return null;
  if ((subTotal - originalSubTotal).abs() <= _tolerance) return null;
  final fixed = subTotal - linesTotal;
  if ((subTotal - 2 * linesTotal).abs() <= _tolerance) return fixed;
  if ((fixed - originalSubTotal).abs() <= _tolerance) return fixed;
  return null;
}

/// A few francs of rounding.
const _tolerance = 1.0;

/// Whether a row whose sale is not on this till looks doubled (twice its
/// lines). Such a row is never written; the sweep reports it as unverified.
bool _looksDoubledWithoutSale({
  required double subTotal,
  required double linesTotal,
}) =>
    linesTotal > 0 &&
    subTotal > 0 &&
    (subTotal - 2 * linesTotal).abs() <= _tolerance;

/// One copy or refund row as the repair reads it.
typedef ReceiptCopyRow = ({
  String id,
  String receiptType,
  // As stored (int or double), so the conditional write matches it exactly.
  num subTotal,
  String? originalId,
  String? exchangeId,
});

/// What the repair reads and writes. Ditto in the app ([DittoReceiptCopyStore]).
abstract class ReceiptCopyRepairStore {
  /// The branch's copy and refund rows with an id after [afterId], in id
  /// order, at most [limit].
  Future<List<ReceiptCopyRow>> copyRows({
    required String branchId,
    String? afterId,
    required int limit,
  });

  /// The total of each row's lines, for the rows in [ids].
  Future<Map<String, double>> linesTotals(List<String> ids);

  /// The stored subTotal of each row in [ids].
  Future<Map<String, num>> subTotals(List<String> ids);

  /// Sets the row's subTotal to [to] only while it still reads [from].
  /// True when the row changed.
  Future<bool> setSubTotal(
    String id, {
    required num from,
    required double to,
    required String updatedAt,
  });
}

/// What one sweep found.
typedef ReceiptCopyRepairResult = ({
  int rows,
  int doubled,
  int fixed,
  int unsettled,
  int unverified,
});

/// How long candidates must stay unchanged before they are written: long
/// enough for lines still syncing in with their row to arrive.
Future<void> _settle() => Future<void>.delayed(const Duration(seconds: 30));

/// Lets frames and taps run between chunks: Ditto shares the UI isolate.
Future<void> _yieldToUi() =>
    Future<void>.delayed(const Duration(milliseconds: 16));

/// Pages through the branch's copy and refund rows and brings those saved at
/// twice the sale back ([fixedReceiptCopySubTotal]).
///
/// - Reads [pageSize] rows at a time and yields to the UI after every read and
///   every 25 writes, so a till with years of rows never stalls a frame.
/// - Safe to run again: the decision comes from the row itself, so a row
///   repaired before (here or on another till) is left alone, and a row that
///   synced in since the last run is repaired now. Each write is conditional
///   on the subTotal it read.
/// - Before writing, waits for [settle] and reads the candidates again. A row whose
///   subTotal or lines changed meanwhile (still syncing) is left for the next
///   run and counted as `unsettled`.
/// - A row whose sale is not readable on this till is never written: it is
///   counted as `unverified` when it looks doubled.
/// - Without [write] it only counts.
Future<ReceiptCopyRepairResult> runReceiptCopyRepair(
  ReceiptCopyRepairStore store, {
  required String branchId,
  required bool write,
  int pageSize = 200,
  Future<void> Function() settle = _settle,
  Future<void> Function() yieldToUi = _yieldToUi,
}) async {
  var rows = 0;
  var unverified = 0;
  final candidates =
      <
        ({
          ReceiptCopyRow row,
          double linesTotal,
          double? originalSubTotal,
          double target,
        })
      >[];

  String? afterId;
  while (true) {
    final page = await store.copyRows(
      branchId: branchId,
      afterId: afterId,
      limit: pageSize,
    );
    if (page.isEmpty) break;
    afterId = page.last.id;
    // Exchange returns write their lines before their row: never doubled.
    final eligible = [
      for (final r in page)
        if ((r.exchangeId ?? '').isEmpty && r.id.isNotEmpty) r,
    ];
    rows += eligible.length;
    if (eligible.isNotEmpty) {
      final lines = await store.linesTotals([for (final r in eligible) r.id]);
      final originals = await store.subTotals(_originalIds(eligible));
      for (final r in eligible) {
        final linesTotal = lines[r.id] ?? 0;
        final originalSubTotal = originals[r.originalId]?.toDouble();
        final target = fixedReceiptCopySubTotal(
          subTotal: r.subTotal.toDouble(),
          linesTotal: linesTotal,
          originalSubTotal: originalSubTotal,
        );
        if (target == null) {
          if (originalSubTotal == null &&
              _looksDoubledWithoutSale(
                subTotal: r.subTotal.toDouble(),
                linesTotal: linesTotal,
              )) {
            unverified++;
          }
          continue;
        }
        candidates.add((
          row: r,
          linesTotal: linesTotal,
          originalSubTotal: originalSubTotal,
          target: target,
        ));
      }
    }
    await yieldToUi();
    if (page.length < pageSize) break;
  }

  var fixed = 0;
  var unsettled = 0;
  if (write && candidates.isNotEmpty) {
    await settle();
    final now = DateTime.now().toUtc().toIso8601String();
    for (var i = 0; i < candidates.length; i += pageSize) {
      final part = candidates.sublist(
        i,
        i + pageSize > candidates.length ? candidates.length : i + pageSize,
      );
      final ids = [for (final c in part) c.row.id];
      final subTotals = await store.subTotals(ids);
      final lines = await store.linesTotals(ids);
      final originals = await store.subTotals(
        _originalIds([for (final c in part) c.row]),
      );
      for (final c in part) {
        final subTotal = subTotals[c.row.id];
        final linesTotal = lines[c.row.id] ?? 0;
        final originalSubTotal = originals[c.row.originalId]?.toDouble();
        final unchanged =
            subTotal != null &&
            subTotal == c.row.subTotal &&
            linesTotal == c.linesTotal &&
            originalSubTotal == c.originalSubTotal;
        if (!unchanged) {
          unsettled++;
          continue;
        }
        final changed = await store.setSubTotal(
          c.row.id,
          from: c.row.subTotal,
          to: c.target,
          updatedAt: now,
        );
        if (!changed) {
          unsettled++;
          continue;
        }
        fixed++;
        if (fixed % 25 == 0) await yieldToUi();
      }
      await yieldToUi();
    }
  }

  return (
    rows: rows,
    doubled: candidates.length,
    fixed: fixed,
    unsettled: unsettled,
    unverified: unverified,
  );
}

List<String> _originalIds(Iterable<ReceiptCopyRow> rows) => {
  for (final r in rows)
    if (r.originalId != null && r.originalId!.isNotEmpty) r.originalId!,
}.toList();

/// Brings copy and refund rows saved at twice the sale back to the sale's
/// amount on this till's branch. See [runReceiptCopyRepair].
///
/// Started well after startup and not awaited, so it never delays startup or
/// Pay. There is no one-shot latch: rows keep arriving by sync (and from tills
/// still on an older build), so it runs again at a later start, at most every
/// 6 hours with the [repairDoubledReceiptCopiesFlag] flag and once a day as a
/// dry run without it. The dry run counts and reports (counts, never names or
/// amounts) and writes nothing.
Future<void> repairDoubledReceiptCopies() async {
  try {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) return;
    final ditto = DittoService.instance.dittoInstance;
    if (ditto == null) return;

    final prefs = await SharedPreferences.getInstance();
    final keyPrefix = 'doubled_receipt_copy_repair_v1_$branchId';

    final write = await ProxyService.productAnalytics
        .isFeatureEnabled(repairDoubledReceiptCopiesFlag)
        .timeout(const Duration(seconds: 5), onTimeout: () => false)
        .catchError((_) => false);

    final lastRunKey = '${keyPrefix}_last_${write ? 'write' : 'dry_run'}';
    final lastRun = prefs.getInt(lastRunKey) ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final every = write ? const Duration(hours: 6) : const Duration(hours: 24);
    if (nowMs - lastRun < every.inMilliseconds) return;
    await prefs.setInt(lastRunKey, nowMs);
    // The one-shot latch of the first build of this repair; no longer read.
    await prefs.remove(keyPrefix);

    final watch = Stopwatch()..start();
    final result = await runReceiptCopyRepair(
      DittoReceiptCopyStore(ditto),
      branchId: branchId,
      write: write,
    );
    watch.stop();

    talker.info(
      'repairDoubledReceiptCopies: ${result.rows} copy/refund rows, '
      '${result.doubled} doubled, ${result.fixed} fixed, '
      '${result.unsettled} still syncing, '
      '${result.unverified} without their sale (write=$write) '
      'in ${watch.elapsedMilliseconds}ms',
    );
    // Reports again only when the counts change.
    final reportedKey = '${keyPrefix}_reported';
    final reported =
        '${write ? 'write' : 'dry_run'}:${result.doubled}:${result.fixed}:'
        '${result.unverified}';
    if (prefs.getString(reportedKey) == reported) return;
    await prefs.setString(reportedKey, reported);
    unawaited(
      ProxyService.productAnalytics
          .track(
            'receipt_copy_repair',
            properties: {
              'mode': write ? 'write' : 'dry_run',
              'rows': result.rows,
              'doubled': result.doubled,
              'fixed': result.fixed,
              'unsettled': result.unsettled,
              'unverified': result.unverified,
              'ms': watch.elapsedMilliseconds,
            },
          )
          .catchError((_) {}),
    );
  } catch (e, s) {
    // A failed sweep is retried at a later start; it must never affect one.
    talker.error('repairDoubledReceiptCopies: $e', s);
  }
}

/// [ReceiptCopyRepairStore] over the till's Ditto store.
class DittoReceiptCopyStore implements ReceiptCopyRepairStore {
  DittoReceiptCopyStore(this._ditto);

  final Ditto _ditto;

  @override
  Future<List<ReceiptCopyRow>> copyRows({
    required String branchId,
    String? afterId,
    required int limit,
  }) async {
    final typeArgs = {
      for (var i = 0; i < receiptCopyRowTypes.length; i++)
        'rt$i': receiptCopyRowTypes[i],
    };
    final typeClause = typeArgs.keys
        .map((k) => 'receiptType = :$k')
        .join(' OR ');
    final result = await _ditto.store.execute(
      'SELECT _id, receiptType, subTotal, exchangeId, originalTransactionId '
      'FROM transactions WHERE branchId = :branchId AND ($typeClause)'
      '${afterId == null ? '' : ' AND _id > :afterId'} '
      'ORDER BY _id LIMIT :limit',
      arguments: {
        'branchId': branchId,
        ...typeArgs,
        if (afterId != null) 'afterId': afterId,
        'limit': limit,
      },
    );
    final rows = <ReceiptCopyRow>[];
    for (final item in result.items) {
      final data = Map<String, dynamic>.from(item.value);
      rows.add((
        id: data['_id']?.toString() ?? '',
        receiptType: data['receiptType']?.toString() ?? '',
        subTotal: (data['subTotal'] as num?) ?? 0,
        originalId: data['originalTransactionId']?.toString(),
        exchangeId: data['exchangeId']?.toString(),
      ));
    }
    return rows;
  }

  @override
  Future<Map<String, double>> linesTotals(List<String> ids) => _sumBy(
    ids: ids,
    dql:
        'SELECT transactionId, totAmt, price, qty FROM transaction_items '
        'WHERE transactionId IN',
    keyField: 'transactionId',
    value: (d) =>
        (d['totAmt'] as num?)?.toDouble() ??
        ((d['price'] as num?)?.toDouble() ?? 0) *
            ((d['qty'] as num?)?.toDouble() ?? 0),
  );

  @override
  Future<Map<String, num>> subTotals(List<String> ids) async {
    final out = <String, num>{};
    await _forEachIn(
      ids: ids,
      dql: 'SELECT _id, subTotal FROM transactions WHERE _id IN',
      onRow: (d) {
        final id = d['_id']?.toString();
        if (id != null) out[id] = (d['subTotal'] as num?) ?? 0;
      },
    );
    return out;
  }

  @override
  Future<bool> setSubTotal(
    String id, {
    required num from,
    required double to,
    required String updatedAt,
  }) async {
    final result = await _ditto.store.execute(
      'UPDATE transactions SET subTotal = :to, updatedAt = :updatedAt '
      'WHERE _id = :id AND subTotal = :from',
      arguments: {'to': to, 'updatedAt': updatedAt, 'id': id, 'from': from},
    );
    return result.mutatedDocumentIDs().isNotEmpty;
  }

  Future<Map<String, double>> _sumBy({
    required List<String> ids,
    required String dql,
    required String keyField,
    required double Function(Map<String, dynamic>) value,
  }) async {
    final out = <String, double>{};
    await _forEachIn(
      ids: ids,
      dql: dql,
      onRow: (d) {
        final key = d[keyField]?.toString();
        if (key != null) out[key] = (out[key] ?? 0) + value(d);
      },
    );
    return out;
  }

  /// Runs `[dql] (:k0, :k1, …)` over [ids] in chunks of 200, yielding between.
  Future<void> _forEachIn({
    required List<String> ids,
    required String dql,
    required void Function(Map<String, dynamic>) onRow,
  }) async {
    const chunk = 200;
    for (var i = 0; i < ids.length; i += chunk) {
      final part = ids.sublist(
        i,
        i + chunk > ids.length ? ids.length : i + chunk,
      );
      final args = {for (var j = 0; j < part.length; j++) 'k$j': part[j]};
      final result = await _ditto.store.execute(
        '$dql (${args.keys.map((k) => ':$k').join(', ')})',
        arguments: args,
      );
      for (final item in result.items) {
        onRow(Map<String, dynamic>.from(item.value));
      }
      await _yieldToUi();
    }
  }
}
