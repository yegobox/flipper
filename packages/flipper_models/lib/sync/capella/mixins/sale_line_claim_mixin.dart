import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:talker/talker.dart';

/// Lines whose claim could not be given back after a failed deduct. They hold
/// a claim for work that never ran, so the next claim attempt clears them
/// first. Completed deductions never land here, so they are never cleared.
final Set<String> _pendingClaimReleases = <String>{};

/// Claims on stored sale lines so a stock deduction runs once per line
/// (see [StockInterface.claimSaleLineStockDeduction]).
mixin CapellaSaleLineClaimMixin implements StockInterface {
  Talker get talker;
  DittoService get dittoService => DittoService.instance;

  @override
  Future<Set<String>> claimSaleLineStockDeduction(List<String> lineIds) async {
    final ditto = dittoService.dittoInstance;
    if (ditto == null) return lineIds.toSet();
    final claimed = <String>{};
    final at = DateTime.now().toUtc().toIso8601String();
    for (final id in lineIds.toSet()) {
      if (_pendingClaimReleases.contains(id) && await _release(ditto, id)) {
        _pendingClaimReleases.remove(id);
      }
      try {
        // One local UPDATE is the compare-and-set: only the call that finds
        // the field empty changes the document.
        final r = await ditto.store.execute(
          'UPDATE transaction_items SET $saleLineStockClaimField = :at '
          'WHERE (_id = :id OR id = :id) '
          'AND ($saleLineStockClaimField IS NULL '
          'OR $saleLineStockClaimField IS MISSING)',
          arguments: {'at': at, 'id': id},
        );
        if (r.mutatedDocumentIDs().isNotEmpty) {
          claimed.add(id);
        } else {
          // Nothing changed: either another attempt holds the claim, or the
          // line is not stored here at all (nothing to guard, deduct it).
          final stored = await ditto.store.execute(
            'SELECT _id FROM transaction_items '
            'WHERE _id = :id OR id = :id LIMIT 1',
            arguments: {'id': id},
          );
          if (stored.items.isEmpty) claimed.add(id);
        }
      } catch (e) {
        // Fail open: the quantityShipped guard still applies, and a sale
        // must never lose its deduction because a claim could not be written.
        talker.warning('claimSaleLineStockDeduction($id) failed: $e');
        claimed.add(id);
      }
    }
    return claimed;
  }

  @override
  Future<void> releaseSaleLineStockDeduction(Iterable<String> lineIds) async {
    final ditto = dittoService.dittoInstance;
    for (final id in lineIds.toSet()) {
      if (ditto == null || !await _release(ditto, id)) {
        _pendingClaimReleases.add(id);
      }
    }
  }

  Future<bool> _release(dynamic ditto, String id) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await ditto.store.execute(
          'UPDATE transaction_items SET $saleLineStockClaimField = null '
          'WHERE _id = :id OR id = :id',
          arguments: {'id': id},
        );
        return true;
      } catch (e) {
        talker.warning('releaseSaleLineStockDeduction($id) failed: $e');
      }
    }
    return false;
  }
}
