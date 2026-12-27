import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';

/// Read-only views over a transfer's dispatch and receipt state.
///
/// A request approved before the receive step existed has no
/// [InventoryRequest.receiptRequired]: its stock already reached the receiver
/// at approval, so nothing is ever outstanding on it.

int _requested(TransactionItem item) {
  final requested = item.quantityRequested ?? item.qty.round();
  return requested < 1 ? 0 : requested;
}

/// Units of [item] sent but not yet confirmed by the receiver (in transit).
int transferOutstanding(InventoryRequest request, TransactionItem item) {
  if (request.receiptRequired != true) return 0;
  final receipt = request.receipts[item.id];
  final left =
      (item.quantityApproved ?? 0) -
      (receipt?.received ?? 0) -
      (receipt?.lost ?? 0);
  return left < 0 ? 0 : left;
}

/// True while any line of [request] is on the road.
bool isTransferInTransit(InventoryRequest request) =>
    (request.transactionItems ?? const <TransactionItem>[]).any(
      (item) => transferOutstanding(request, item) > 0,
    );

/// Units the receiver recorded as lost in transit, over all lines.
int transferLostUnits(InventoryRequest request) =>
    request.receipts.values.fold(0, (sum, receipt) => sum + receipt.lost);

/// Units the receiver confirmed, over all lines.
int transferReceivedUnits(InventoryRequest request) =>
    request.receipts.values.fold(0, (sum, receipt) => sum + receipt.received);

/// Everything requested was sent and every unit sent is accounted for
/// (received or lost). Only then is the request `fulfilled`.
bool isTransferFullyReceived(InventoryRequest request) {
  if (request.receiptRequired != true) return false;
  final items = request.transactionItems ?? const <TransactionItem>[];
  if (items.isEmpty) return false;
  return items.every(
    (item) =>
        (item.quantityApproved ?? 0) >= _requested(item) &&
        transferOutstanding(request, item) == 0,
  );
}

/// Whether the next approval of [request] should use the two-step flow
/// (sender's stock leaves now, receiver's arrives on Receive).
///
/// True for new requests and for any request already in that flow. A request
/// an older app half-approved (stock already given to the receiver, no
/// [InventoryRequest.receiptRequired]) finishes the old way so the receiver is
/// never credited twice.
bool usesTransferReceiptStep(InventoryRequest request) {
  if (request.receiptRequired == true) return true;
  final items = request.transactionItems ?? const <TransactionItem>[];
  return !items.any((item) => (item.quantityApproved ?? 0) > 0);
}

/// Reads the two-step transfer fields of a `stock_requests` document.
extension StockTransferDocFields on InventoryRequest {
  void readTransferFields(Map<String, dynamic> data) {
    receiptRequired = data['receiptRequired'] == true;
    destVariants = {
      if (data['destVariants'] is Map)
        for (final e in (data['destVariants'] as Map).entries)
          if (e.value != null) e.key.toString(): e.value.toString(),
    };
    receiptClaims = TransferReceiptClaim.parseDocument(data);
    receipts = TransferReceiptClaim.aggregate(receiptClaims);
    receivedAt = data['receivedAt'] == null
        ? null
        : DateTime.tryParse(data['receivedAt'].toString());
    receivedBy = data['receivedBy']?.toString();
    rraOutLegs = TransferRraLeg.parseAll(data['rraOutLegs']);
    rraInLegs = TransferRraLeg.parseAll(data['rraInLegs']);

    DateTime? at(String key) =>
        data[key] == null ? null : DateTime.tryParse(data[key].toString());
    String? text(String key) => data[key]?.toString();
    driverUserId = text('driverUserId');
    driverName = text('driverName');
    driverAssignedAt = at('driverAssignedAt');
    handoverSecret = text('handoverSecret');
    pickedUpAt = at('pickedUpAt');
    driverConfirmedAt = at('driverConfirmedAt');
    handoverAt = at('handoverAt');
    handoverMethod = text('handoverMethod');
    handedOverBy = text('handedOverBy');
    handoverOverrideBy = text('handoverOverrideBy');
    handoverOverrideReason = text('handoverOverrideReason');
  }
}

/// The short name staff use for a request: the first 5 characters of its id,
/// in capitals. Texts add their own #.
String shortRequestReference(String requestId) =>
    (requestId.length > 5 ? requestId.substring(0, 5) : requestId)
        .toUpperCase();

/// The status to show for [request]: [RequestStatus.inTransit] while any line
/// is on the road, otherwise the stored status (pending when unset).
String transferDisplayStatus(InventoryRequest request) =>
    isTransferInTransit(request)
    ? RequestStatus.inTransit
    : (request.status ?? RequestStatus.pending);

/// Whether [request] belongs under the status tab [filter], judged the way
/// its chip is ([transferDisplayStatus]) rather than by the stored status.
///
/// - **In transit**: anything still on the road, whatever its stored status.
/// - **A stored status** (Approved, Fulfilled, ...): that status and nothing
///   on the road, so an approved transfer in transit shows under In transit,
///   not twice.
/// - **Pending** (everything open) and **all**: no further filter.
///
/// The query narrows by stored status first ([stockRequestStatusClause]);
/// this settles what the query cannot compute.
bool matchesTransferTab(InventoryRequest request, String filter) {
  if (filter == 'all' || filter == RequestStatus.pending) return true;
  return transferDisplayStatus(request) == filter;
}

/// How many rows a tab's query fetches to fill a page of [limit].
///
/// Whether a transfer is still on the road depends on its receipt claims,
/// which a query cannot add up, so [matchesTransferTab] drops some rows after
/// the query's `LIMIT`. Those tabs fetch extra so the dropped rows don't push
/// the ones that belong off the page; callers keep the first [limit] that
/// match.
int transferTabFetchLimit(String filter, int limit) =>
    filter == 'all' || filter == RequestStatus.pending ? limit : limit * 4;

/// The ` AND …` status clause of a `stock_requests` query.
///
/// [filter] is `'all'`, a stored status (bound as `:status`),
/// [RequestStatus.inTransit] (sent under the two-step flow and not marked
/// fulfilled), or [RequestStatus.pending], meaning everything still open:
/// pending and processing, plus partly sent ([openIncludesPartial]) and sent
/// but not received ([openIncludesInTransit]).
String stockRequestStatusClause(
  String filter, {
  bool openIncludesPartial = false,
  bool openIncludesInTransit = false,
}) {
  const sent =
      "(status = '${RequestStatus.approved}' "
      "OR status = '${RequestStatus.partiallyApproved}')";
  if (filter == 'all') return '';
  if (filter == RequestStatus.inTransit) {
    return ' AND receiptRequired = true AND $sent';
  }
  if (filter != RequestStatus.pending) return ' AND status = :status';
  return " AND (status = '${RequestStatus.pending}'"
      " OR status = '${RequestStatus.processing}'"
      "${openIncludesPartial ? " OR status = '${RequestStatus.partiallyApproved}'" : ''}"
      "${openIncludesInTransit ? " OR (status = '${RequestStatus.approved}' AND receiptRequired = true)" : ''})";
}

/// Claims that came second for units another device already received.
///
/// Per line, claims are taken oldest first (every device sorts the same way)
/// until the units sent are used up; the rest are duplicates. Each one is
/// taken back only by the device that wrote it.
List<TransferReceiptClaim> duplicateTransferClaims(InventoryRequest request) {
  final sent = {
    for (final item in request.transactionItems ?? const <TransactionItem>[])
      item.id: item.quantityApproved ?? 0,
  };
  final used = <String, int>{};
  final duplicates = <TransferReceiptClaim>[];
  for (final claim in request.receiptClaims) {
    if (claim.voided) continue;
    final units = claim.received + claim.lost;
    final soFar = used[claim.lineId] ?? 0;
    if (soFar + units > (sent[claim.lineId] ?? 0)) {
      duplicates.add(claim);
    } else {
      used[claim.lineId] = soFar + units;
    }
  }
  return duplicates;
}
