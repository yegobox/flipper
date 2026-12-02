import 'package:supabase_models/brick/models/branch.model.dart';
import 'package:supabase_models/brick/models/financing.model.dart';
import 'package:supabase_models/brick/models/stock_transfer.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:uuid/uuid.dart';

class InventoryRequest {
  final String id;
  String? mainBranchId;
  String? subBranchId;

  DateTime? createdAt;
  // e.g., "pending", "approved", "partiallyApproved", "rejected", "fulfilled"
  String? status;
  DateTime? deliveryDate;
  String? deliveryNote;
  String? orderNote;
  bool? customerReceivedOrder = false;
  bool? driverRequestDeliveryConfirmation = false;
  int? driverId;

  DateTime? updatedAt;
  num? itemCounts;

  String? bhfId;
  String? tinNumber;

  // audit fields
  String? approvedBy;
  DateTime? approvedAt;

  // stock financing
  Financing? financing;
  String? financingId;

  List<TransactionItem>? transactionItems;

  Branch? branch;
  // the requester same as subBranchId but this will use uuid representation of the subBranchId
  String? branchId;

  // --- two-step transfer (see stock_transfer.dart) -------------------------
  // Sender-owned: set at the first dispatch. Without it (requests approved
  // before the receive step existed) the receiver was credited at approval.
  bool? receiptRequired;

  /// Sender-owned: request line id -> the receiver's own variant id, prepared
  /// at dispatch so the receiving device never needs the sender's variants.
  Map<String, String> destVariants;

  /// Receiver-owned: every receive, one `rc_<id>` field each, oldest first.
  List<TransferReceiptClaim> receiptClaims;

  /// Request line id -> what arrived / was lost: the total of the
  /// [receiptClaims] that stand.
  Map<String, TransferLineReceipt> receipts;
  DateTime? receivedAt;
  String? receivedBy;

  /// RRA stock movements: `13` legs posted by the sender, `04` by the receiver.
  List<TransferRraLeg> rraOutLegs;
  List<TransferRraLeg> rraInLegs;
  InventoryRequest({
    String? id,
    this.mainBranchId,
    this.bhfId,
    this.tinNumber,
    this.itemCounts,
    this.subBranchId,
    this.createdAt,
    this.status,
    required this.branchId,
    this.branch,
    this.deliveryDate,
    this.deliveryNote,
    this.financingId,
    this.orderNote,
    this.customerReceivedOrder,
    this.driverRequestDeliveryConfirmation,
    this.driverId,
    this.transactionItems,
    this.updatedAt,
    this.financing,
    this.approvedBy,
    this.approvedAt,
    this.receiptRequired,
    Map<String, String>? destVariants,
    Map<String, TransferLineReceipt>? receipts,
    List<TransferReceiptClaim>? receiptClaims,
    this.receivedAt,
    this.receivedBy,
    List<TransferRraLeg>? rraOutLegs,
    List<TransferRraLeg>? rraInLegs,
  })  : id = id ?? const Uuid().v4(),
        destVariants = destVariants ?? {},
        receipts = receipts ?? {},
        receiptClaims = receiptClaims ?? [],
        rraOutLegs = rraOutLegs ?? [],
        rraInLegs = rraInLegs ?? [];

  Future<InventoryRequest> copyWith({
    Branch? branch,
    Financing? financing,
    List<TransactionItem>? transactionItems,
  }) async {
    return InventoryRequest(
      id: id,
      mainBranchId: mainBranchId,
      subBranchId: subBranchId,
      branchId: branchId,
      createdAt: createdAt,
      status: status,
      deliveryDate: deliveryDate,
      deliveryNote: deliveryNote,
      financingId: financingId,
      orderNote: orderNote,
      customerReceivedOrder: customerReceivedOrder,
      driverRequestDeliveryConfirmation: driverRequestDeliveryConfirmation,
      driverId: driverId,
      transactionItems: transactionItems ?? this.transactionItems,
      updatedAt: updatedAt,
      itemCounts: itemCounts,
      bhfId: bhfId,
      tinNumber: tinNumber,
      financing: financing ?? this.financing,
      branch: branch ?? this.branch,
      approvedBy: approvedBy,
      approvedAt: approvedAt,
      receiptRequired: receiptRequired,
      destVariants: Map.of(destVariants),
      receipts: Map.of(receipts),
      receiptClaims: List.of(receiptClaims),
      receivedAt: receivedAt,
      receivedBy: receivedBy,
      rraOutLegs: List.of(rraOutLegs),
      rraInLegs: List.of(rraInLegs),
    );
  }

  /// A copy with [next] as its receipts, for working out receipt state
  /// (status, lines, legs and branch ids; not financing or delivery fields).
  InventoryRequest copyWithReceipts(Map<String, TransferLineReceipt> next) =>
      InventoryRequest(
        id: id,
        mainBranchId: mainBranchId,
        subBranchId: subBranchId,
        branchId: branchId,
        createdAt: createdAt,
        status: status,
        transactionItems: transactionItems,
        updatedAt: updatedAt,
        approvedBy: approvedBy,
        approvedAt: approvedAt,
        receiptRequired: receiptRequired,
        destVariants: destVariants,
        receipts: next,
        receivedAt: receivedAt,
        receivedBy: receivedBy,
        rraOutLegs: rraOutLegs,
        rraInLegs: rraInLegs,
      );
}
