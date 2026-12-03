import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:uuid/uuid.dart';

/// The id a new stock request is written under: the caller's own (so a
/// retry of the same send lands on the same request) or a fresh one.
String stockRequestId(String? requested) => requested ?? const Uuid().v4();

/// Whether the supplier has not touched a sent request yet: still pending,
/// nothing approved or shipped. Only then may a retry of the send rewrite
/// it with what the requester sees now.
bool stockRequestUntouched(InventoryRequest request) =>
    request.status == RequestStatus.pending &&
    (request.transactionItems ?? const <TransactionItem>[]).every(
      (line) =>
          (line.quantityApproved ?? 0) == 0 && (line.quantityShipped ?? 0) == 0,
    );

/// The request's lines as stored on its `stock_requests` document.
List<Map<String, dynamic>> stockRequestLineDocs(
  List<TransactionItem> items,
  String requestId,
) => [
  for (final item in items)
    {
      'id': item.id,
      'name': item.name,
      'qty': item.qty,
      'price': item.price,
      'discount': item.discount,
      'prc': item.prc,
      'ttCatCd': item.ttCatCd,
      'quantityRequested': item.qty,
      'quantityApproved': 0,
      'quantityShipped': 0,
      'transactionId': item.transactionId,
      'variantId': item.variantId,
      'inventoryRequestId': requestId,
    },
];
