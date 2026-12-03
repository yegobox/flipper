import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

/// One product on a stock request being written, from the supplying branch's
/// catalogue.
@immutable
class RequestStockLine {
  const RequestStockLine({required this.variant, required this.qty});

  /// The supplier's variant: approval takes stock from it.
  final Variant variant;
  final int qty;

  /// What the request costs per unit: the supply price, else the retail one.
  double get unitPrice {
    final supply = variant.supplyPrice ?? 0;
    return supply > 0 ? supply : (variant.retailPrice ?? 0);
  }
}

/// The request a phone is putting together: which products, how many.
///
/// Lives only while the flow is open. Nothing is written until [send].
class RequestStockDraft extends ChangeNotifier {
  final Map<String, RequestStockLine> _lines = {};

  /// In the order they were added.
  List<RequestStockLine> get lines => List.unmodifiable(_lines.values);

  bool get isEmpty => _lines.isEmpty;

  int get lineCount => _lines.length;

  int get unitCount => _lines.values.fold(0, (sum, l) => sum + l.qty);

  int qtyOf(String variantId) => _lines[variantId]?.qty ?? 0;

  /// Sets [variant] to [qty]; zero or less takes it off the request.
  void set(Variant variant, int qty) {
    if (qty <= 0) {
      if (_lines.remove(variant.id) == null) return;
    } else {
      if (_lines[variant.id]?.qty == qty) return;
      _lines[variant.id] = RequestStockLine(variant: variant, qty: qty);
    }
    notifyListeners();
  }

  /// The request's lines as `createStockRequest` takes them: the supplier's
  /// variant, the quantity asked for, nothing approved yet.
  @visibleForTesting
  List<TransactionItem> toTransactionItems({String Function()? newId}) {
    final id = newId ?? const Uuid().v4;
    return [
      for (final line in _lines.values)
        TransactionItem(
          id: id(),
          name: line.variant.name,
          qty: line.qty.toDouble(),
          price: line.unitPrice,
          prc: line.unitPrice,
          discount: 0,
          ttCatCd: line.variant.taxTyCd ?? 'B',
          variantId: line.variant.id,
          quantityRequested: line.qty,
          quantityApproved: 0,
        ),
    ];
  }

  /// Sends the request to [supplierBranchId] for [requesterBranchId] and
  /// returns its id. The supplier then sees it under Needs you.
  Future<String> send({
    required DatabaseSyncInterface store,
    required String supplierBranchId,
    required String requesterBranchId,
    String? note,
  }) {
    if (_lines.isEmpty) {
      throw StateError('a stock request needs at least one line');
    }
    if (supplierBranchId == requesterBranchId) {
      throw StateError('a branch cannot request stock from itself');
    }
    final trimmed = note?.trim();
    return store.createStockRequest(
      toTransactionItems(),
      mainBranchId: supplierBranchId,
      subBranchId: requesterBranchId,
      orderNote: trimmed == null || trimmed.isEmpty ? null : trimmed,
    );
  }
}
