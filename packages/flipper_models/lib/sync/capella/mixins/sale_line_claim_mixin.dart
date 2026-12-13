import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/utils/stock_qty_milli.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:talker/talker.dart';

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
        if (r.mutatedDocumentIDs().isNotEmpty) claimed.add(id);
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
    if (ditto == null) return;
    for (final id in lineIds.toSet()) {
      try {
        await ditto.store.execute(
          'UPDATE transaction_items SET $saleLineStockClaimField = null '
          'WHERE _id = :id OR id = :id',
          arguments: {'id': id},
        );
      } catch (e) {
        talker.warning('releaseSaleLineStockDeduction($id) failed: $e');
      }
    }
  }
}
