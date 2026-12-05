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
/// The most one line can ask for: a typo of extra zeros shouldn't reach the
/// supplier as a real request.
const int kMaxRequestQty = 99999;

class RequestStockDraft extends ChangeNotifier {
  final Map<String, RequestStockLine> _lines = {};

  /// In the order they were added.
  List<RequestStockLine> get lines => List.unmodifiable(_lines.values);

  bool get isEmpty => _lines.isEmpty;

  int get lineCount => _lines.length;

  int get unitCount => _lines.values.fold(0, (sum, l) => sum + l.qty);

  int qtyOf(String variantId) => _lines[variantId]?.qty ?? 0;

  /// Sets [variant] to [qty] (at most [kMaxRequestQty]); zero or less takes
  /// it off the request.
  void set(Variant variant, int qty) {
    if (qty > kMaxRequestQty) qty = kMaxRequestQty;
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
  ///
  /// One request per draft: a second call while the first is on its way, or
  /// after it was sent, returns the same request instead of sending a
  /// duplicate (a double tap). A failed send can be tried again.
  Future<String> send({
    required DatabaseSyncInterface store,
    required String supplierBranchId,
    required String requesterBranchId,
    String? supplierBranchName,
    String? note,
  }) {
    return _sent ??=
        _post(
          store: store,
          supplierBranchId: supplierBranchId,
          requesterBranchId: requesterBranchId,
          supplierBranchName: supplierBranchName,
          note: note,
        ).catchError((Object e, StackTrace s) {
          _sent = null;
          Error.throwWithStackTrace(e, s);
        });
  }

  Future<String>? _sent;

  /// Chosen once per draft and sent with every try: a retry after a send
  /// that failed late (the request written, the reply lost) updates that
  /// request instead of adding a second one.
  final String requestId = const Uuid().v4();

  Future<String> _post({
    required DatabaseSyncInterface store,
    required String supplierBranchId,
    required String requesterBranchId,
    String? supplierBranchName,
    String? note,
  }) async {
    if (_lines.isEmpty) {
      throw StateError('a stock request needs at least one line');
    }
    if (supplierBranchId == requesterBranchId) {
      throw StateError('a branch cannot request stock from itself');
    }
    final trimmed = note?.trim();
    return await store.createStockRequest(
      toTransactionItems(),
      mainBranchId: supplierBranchId,
      mainBranchName: supplierBranchName,
      subBranchId: requesterBranchId,
      orderNote: trimmed == null || trimmed.isEmpty ? null : trimmed,
      requestId: requestId,
    );
  }
}
