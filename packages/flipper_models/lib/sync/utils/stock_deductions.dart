import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:synchronized/synchronized.dart';

/// One deduction of a stock at a time: two at once would both read the same
/// quantity, and together take more than there is.
final Map<String, Lock> _deductLocks = {};

/// Runs [take] for every stock, [concurrency] at a time, and returns what each
/// one gave. Every stock is tried even if one fails; then it throws
/// [StockDeductionException], which says what was taken.
///
/// [take] calls `took` as soon as the quantity has left stock, so a failure
/// after that point still counts it.
Future<Map<String, double>> runStockDeductions(
  Map<String, double> deltaByStockId, {
  required int concurrency,
  required Future<void> Function(
    String stockId,
    double delta,
    void Function(double quantity) took,
  )
  take,
}) async {
  final taken = <String, double>{for (final id in deltaByStockId.keys) id: 0};
  Object? failure;
  StackTrace? failedAt;

  Future<void> deduct(MapEntry<String, double> entry) async {
    if (entry.value <= 0) return;
    try {
      await _deductLocks
          .putIfAbsent(entry.key, Lock.new)
          .synchronized(
            () => take(entry.key, entry.value, (q) => taken[entry.key] = q),
          );
    } catch (e, s) {
      failure ??= e;
      failedAt ??= s;
    }
  }

  final entries = deltaByStockId.entries.toList();
  for (var i = 0; i < entries.length; i += concurrency) {
    await Future.wait(entries.skip(i).take(concurrency).map(deduct));
  }
  if (failure case final cause?) {
    Error.throwWithStackTrace(
      StockDeductionException(taken: taken, cause: cause),
      failedAt!,
    );
  }
  return taken;
}
