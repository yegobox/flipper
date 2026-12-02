import 'package:brick_offline_first/brick_offline_first.dart';
import 'package:brick_offline_first_with_supabase/brick_offline_first_with_supabase.dart';
import 'package:brick_sqlite/brick_sqlite.dart';
import 'package:brick_supabase/brick_supabase.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/random.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:supabase_models/brick/models/transaction_payment_record.model.dart';
import 'package:uuid/uuid.dart';
import 'package:brick_ditto/ditto_sync_adapter.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:supabase_models/sync/ditto_sync_adapter.dart';
import 'package:supabase_models/sync/ditto_sync_coordinator.dart';
import 'package:supabase_models/sync/ditto_sync_generated.dart';
import 'package:supabase_models/brick/repository.dart';

part 'transaction.model.ditto_sync_adapter.g.dart';

@ConnectOfflineFirstWithSupabase(
  supabaseConfig: SupabaseSerializable(tableName: 'transactions'),
)
@DittoAdapter('transactions', syncDirection: SyncDirection.sendOnly)
class ITransaction extends OfflineFirstWithSupabaseModel {
  @Supabase(unique: true)
  @Sqlite(index: true, unique: true)
  final String id;

  String? reference;
  String? categoryId;
  String? transactionNumber;

  String? branchId;

  String? status;

  String? transactionType;
  @Supabase(defaultValue: "0.0")
  double? subTotal;
  String? paymentType;
  @Supabase(defaultValue: "0.0")
  double? cashReceived;
  @Supabase(defaultValue: "0.0")
  double? customerChangeDue;

  DateTime? createdAt;
  // add receipt type offerered on this transaction
  /// remember we also have receipt model where each receipt generated is saved.
  String? receiptType;
  DateTime? updatedAt;

  String? customerId;
  String? customerType;
  String? note;

  DateTime? lastTouched;

  // int categoryId;

  String? ticketName;

  /// Bar Mode: binds a running tab to a floor table ([bar_tables.id]).
  @Sqlite(name: 'table_id')
  @Supabase(name: 'table_id')
  String? tableId;

  // fields when a transaction is created for ordering system
  int? supplierId;

  /// because we can call EBM server to notify about new item saved into our stock
  /// and this operation might fail at time of us making the call and our software can work offline
  /// with no disturbing the operation, we added this field to help us know when to try to re-submit the data
  /// to EBM in case of failure
  @Supabase(defaultValue: "false")
  bool? ebmSynced;

  // Add methods to check type
  @Supabase(defaultValue: "true")
  bool? isIncome;
  @Supabase(defaultValue: "false")
  bool? isExpense;
  @Supabase(defaultValue: "false")
  bool? isRefunded;

  @Sqlite(name: 'refunded_amount')
  @Supabase(name: 'refunded_amount')
  double? refundedAmount;

  @Sqlite(name: 'refund_reason')
  @Supabase(name: 'refund_reason')
  String? refundReason;

  @Sqlite(name: 'refund_method')
  @Supabase(name: 'refund_method')
  String? refundMethod;

  String? customerName;
  String? customerTin;
  String? remark;
  String? customerBhfId;
  String? sarTyCd;
  int? receiptNumber;
  int? totalReceiptNumber;
  int? invoiceNumber;
  bool? isDigitalReceiptGenerated;
  @Supabase(defaultValue: "false")
  bool? receiptPrinted;
  String? receiptFileName;
  String? currentSaleCustomerPhoneNumber;
  String? sarNo;
  String? orgSarNo;
  String? shiftId;
  // LOAN TICKET: Add this property to mark a transaction as a loan
  @Supabase(defaultValue: "false")
  bool? isLoan;
  // DUE DATE: Nullable field for due date of ticket (loan or in progress)
  DateTime? dueDate;

  // LOAN RECOVERY: Fields for loan recovery/auto-billing
  @Supabase(defaultValue: "false")
  bool? isAutoBilled;

  DateTime? nextBillingDate;

  String? billingFrequency;

  @Supabase(defaultValue: "0.0")
  num? billingAmount;

  @Supabase(defaultValue: "1")
  int? totalInstallments;

  @Supabase(defaultValue: "0")
  int? paidInstallments;

  DateTime? lastBilledDate;

  // LOAN TRACKING: Additional fields for better loan management
  @Supabase(defaultValue: "0.0")
  num? originalLoanAmount;

  @Supabase(defaultValue: "0.0")
  num? remainingBalance;

  DateTime? lastPaymentDate;

  @Supabase(defaultValue: "0.0")
  num? lastPaymentAmount;

  String? originalTransactionId;
  bool? isOriginalTransaction;

  /// Shared by the two transactions of one item exchange: the return
  /// (receiptType NR, [originalTransactionId] = the sale) and the new sale
  /// (receiptType NS). Null for every other transaction. See
  /// `isExchangeReturn` in flipper_models.
  ///
  /// Not pushed by Brick: Supabase `transactions.exchange_id` is filled by the
  /// data-connector's Ditto mirror, so an app release never depends on that
  /// column existing.
  @Supabase(ignore: true)
  String? exchangeId;

  /// How RRA signed this sale to a customer with a TIN: `true` when the
  /// branch's server-owned `ebms.purchase_code_required` was off, so saveSales
  /// went out with `custTin`/`prcOrdCd` null and the TIN only in
  /// `receipt.custTin`; `false` when the buyer's purchase code was sent. Null
  /// for every sale without a TIN, and for sales signed before this field.
  ///
  /// A refund or copy follows it instead of the branch's current flag, so it
  /// is signed in the same shape as the original sale. Not pushed by Brick:
  /// Supabase `transactions.purchase_code_skipped` is filled by the
  /// data-connector's Ditto mirror.
  @Supabase(ignore: true)
  bool? purchaseCodeSkipped;

  num? taxAmount;
  int? numberOfItems;
  // all discount found on this transaction
  num? discountAmount;
  @Supabase(ignore: true)
  @OfflineFirst(where: {'transactionId': 'id'})
  List<TransactionItem>? items;

  @Supabase(ignore: true)
  @OfflineFirst(where: {'transactionId': 'id'})
  List<TransactionPaymentRecord>? payments;

  String? customerPhone;
  String? agentId;

  /// Agent tenant user credited for commission (not the cashier session user).
  @Sqlite(name: 'attributed_agent_user_id')
  @Supabase(name: 'attributed_agent_user_id')
  String? attributedAgentUserId;

  /// `fixed` or `percent`.
  @Sqlite(name: 'agent_commission_type')
  @Supabase(name: 'agent_commission_type')
  String? agentCommissionType;

  @Sqlite(name: 'agent_commission_value')
  @Supabase(name: 'agent_commission_value')
  num? agentCommissionValue;

  @Sqlite(name: 'agent_commission_amount')
  @Supabase(name: 'agent_commission_amount')
  num? agentCommissionAmount;

  /// Ticket Review + Handover workflow (opt-in per business). Reviewer who
  /// confirmed the declared payment landed in the right channel.
  @Sqlite(name: 'reviewed_by')
  @Supabase(name: 'reviewed_by')
  String? reviewedBy;

  @Sqlite(name: 'reviewed_at')
  @Supabase(name: 'reviewed_at')
  DateTime? reviewedAt;

  /// Stock manager who confirmed the item physically left stock. Setting
  /// this transitions the ticket to its final `completed` status.
  @Sqlite(name: 'handover_by')
  @Supabase(name: 'handover_by')
  String? handoverBy;

  @Sqlite(name: 'handover_at')
  @Supabase(name: 'handover_at')
  DateTime? handoverAt;

  @Sqlite(name: 'cashier_name')
  @Supabase(name: 'cashier_name')
  String? cashierName;

  /// Ditto / install scope for pending carts so multiple devices under one login do not share state.
  @Sqlite(name: 'device_id')
  @Supabase(name: 'device_id')
  String? deviceId;

  /// Tracks which strategy/database this transaction was loaded from
  /// This ensures we delete from the correct database (Capella/Ditto or CloudSync/SQLite)
  @Supabase(ignore: true)
  @Sqlite(ignore: true)
  Strategy? dataSource;

  ITransaction({
    this.ticketName,
    this.tableId,
    String? id,
    String? categoryId,
    this.transactionNumber,
    this.currentSaleCustomerPhoneNumber,
    this.reference,
    required this.branchId,
    required this.status,
    required this.transactionType,
    double? subTotal,
    required this.paymentType,
    required this.cashReceived,
    required this.customerChangeDue,
    DateTime? createdAt,
    this.receiptType,
    required this.updatedAt,
    String? customerId,
    this.customerType,
    this.note,
    DateTime? lastTouched,
    int? supplierId,
    bool? ebmSynced,
    required this.isIncome,
    required this.isExpense,
    this.isRefunded,
    this.refundedAmount,
    this.refundReason,
    this.refundMethod,
    this.customerName,
    this.customerTin,
    this.remark,
    this.customerBhfId,
    this.receiptFileName,
    this.sarTyCd,
    this.receiptNumber,
    this.totalReceiptNumber,
    bool? isDigitalReceiptGenerated,
    bool? receiptPrinted,
    this.invoiceNumber,
    String? sarNo,
    this.orgSarNo,
    String? shiftId,
    // LOAN TICKET: Add to constructor
    bool? isLoan,
    this.dueDate,
    bool? isAutoBilled,
    this.nextBillingDate,
    this.billingFrequency,
    num? billingAmount,
    int? totalInstallments,
    int? paidInstallments,
    this.lastBilledDate,
    num? originalLoanAmount,
    num? remainingBalance,
    this.lastPaymentDate,
    num? lastPaymentAmount,
    this.originalTransactionId,
    bool? isOriginalTransaction,
    this.exchangeId,
    this.purchaseCodeSkipped,
    num? taxAmount,
    this.numberOfItems,
    num? discountAmount,
    this.items,
    this.payments,
    this.customerPhone,
    required this.agentId,
    this.attributedAgentUserId,
    this.agentCommissionType,
    this.agentCommissionValue,
    this.agentCommissionAmount,
    this.reviewedBy,
    this.reviewedAt,
    this.handoverBy,
    this.handoverAt,
    this.cashierName,
    this.deviceId,
    this.dataSource,
  })  : id = id ?? const Uuid().v4(),
        isLoan = isLoan ?? false,
        isAutoBilled = isAutoBilled ?? false,
        taxAmount = taxAmount ?? 0.0,
        billingAmount = billingAmount ?? 0.0,
        totalInstallments = totalInstallments ?? 1,
        paidInstallments = paidInstallments ?? 0,
        isOriginalTransaction = isOriginalTransaction ?? true,
        originalLoanAmount = originalLoanAmount ?? subTotal,
        remainingBalance =
            remainingBalance ?? (originalLoanAmount ?? subTotal ?? 0.0),
        lastPaymentAmount = lastPaymentAmount ?? 0.0,
        subTotal = subTotal ?? 0.0,
        isDigitalReceiptGenerated = isDigitalReceiptGenerated ?? false,
        receiptPrinted = receiptPrinted ?? false,
        customerId =
            (customerId != null && customerId.isEmpty) ? null : customerId,
        categoryId =
            (categoryId != null && categoryId.isEmpty) ? null : categoryId,
        ebmSynced = ebmSynced ?? false,
        sarNo = sarNo ?? randomNumber().toString(),
        createdAt = createdAt ?? DateTime.now().toUtc(),
        lastTouched = lastTouched ?? DateTime.now().toUtc(),
        shiftId = shiftId;

  ITransaction copyWith({
    String? id,
    String? reference,
    String? categoryId,
    String? transactionNumber,
    String? branchId,
    String? status,
    String? transactionType,
    double? subTotal,
    String? paymentType,
    double? cashReceived,
    double? customerChangeDue,
    DateTime? createdAt,
    String? receiptType,
    DateTime? updatedAt,
    String? customerId,
    String? customerType,
    String? note,
    DateTime? lastTouched,
    int? supplierId,
    bool? ebmSynced,
    bool? isIncome,
    bool? isExpense,
    bool? isRefunded,
    double? refundedAmount,
    String? refundReason,
    String? refundMethod,
    String? customerName,
    String? customerTin,
    String? remark,
    String? customerBhfId,
    String? sarTyCd,
    int? receiptNumber,
    int? totalReceiptNumber,
    int? invoiceNumber,
    bool? isDigitalReceiptGenerated,
    bool? receiptPrinted,
    String? receiptFileName,
    String? currentSaleCustomerPhoneNumber,
    String? sarNo,
    String? orgSarNo,
    String? shiftId,
    bool? isLoan,
    DateTime? dueDate,
    bool? isAutoBilled,
    DateTime? nextBillingDate,
    String? billingFrequency,
    num? billingAmount,
    int? totalInstallments,
    int? paidInstallments,
    DateTime? lastBilledDate,
    num? originalLoanAmount,
    num? remainingBalance,
    DateTime? lastPaymentDate,
    num? lastPaymentAmount,
    String? originalTransactionId,
    bool? isOriginalTransaction,
    String? exchangeId,
    bool? purchaseCodeSkipped,
    num? taxAmount,
    int? numberOfItems,
    num? discountAmount,
    List<TransactionItem>? items,
    List<TransactionPaymentRecord>? payments,
    String? customerPhone,
    String? agentId,
    String? attributedAgentUserId,
    String? agentCommissionType,
    num? agentCommissionValue,
    num? agentCommissionAmount,
    String? reviewedBy,
    DateTime? reviewedAt,
    String? handoverBy,
    DateTime? handoverAt,
    String? cashierName,
    String? deviceId,
    Strategy? dataSource,
    String? ticketName,
    String? tableId,
  }) {
    return ITransaction(
      id: id ?? this.id,
      reference: reference ?? this.reference,
      categoryId: categoryId ?? this.categoryId,
      transactionNumber: transactionNumber ?? this.transactionNumber,
      branchId: branchId ?? this.branchId,
      status: status ?? this.status,
      transactionType: transactionType ?? this.transactionType,
      subTotal: subTotal ?? this.subTotal,
      paymentType: paymentType ?? this.paymentType,
      cashReceived: cashReceived ?? this.cashReceived,
      customerChangeDue: customerChangeDue ?? this.customerChangeDue,
      createdAt: createdAt ?? this.createdAt,
      receiptType: receiptType ?? this.receiptType,
      updatedAt: updatedAt ?? this.updatedAt,
      customerId: customerId ?? this.customerId,
      customerType: customerType ?? this.customerType,
      note: note ?? this.note,
      lastTouched: lastTouched ?? this.lastTouched,
      supplierId: supplierId ?? this.supplierId,
      ebmSynced: ebmSynced ?? this.ebmSynced,
      isIncome: isIncome ?? this.isIncome,
      isExpense: isExpense ?? this.isExpense,
      isRefunded: isRefunded ?? this.isRefunded,
      refundedAmount: refundedAmount ?? this.refundedAmount,
      refundReason: refundReason ?? this.refundReason,
      refundMethod: refundMethod ?? this.refundMethod,
      customerName: customerName ?? this.customerName,
      customerTin: customerTin ?? this.customerTin,
      remark: remark ?? this.remark,
      customerBhfId: customerBhfId ?? this.customerBhfId,
      sarTyCd: sarTyCd ?? this.sarTyCd,
      receiptNumber: receiptNumber ?? this.receiptNumber,
      totalReceiptNumber: totalReceiptNumber ?? this.totalReceiptNumber,
      invoiceNumber: invoiceNumber ?? this.invoiceNumber,
      isDigitalReceiptGenerated:
          isDigitalReceiptGenerated ?? this.isDigitalReceiptGenerated,
      receiptPrinted: receiptPrinted ?? this.receiptPrinted,
      receiptFileName: receiptFileName ?? this.receiptFileName,
      currentSaleCustomerPhoneNumber:
          currentSaleCustomerPhoneNumber ?? this.currentSaleCustomerPhoneNumber,
      sarNo: sarNo ?? this.sarNo,
      orgSarNo: orgSarNo ?? this.orgSarNo,
      shiftId: shiftId ?? this.shiftId,
      isLoan: isLoan ?? this.isLoan,
      dueDate: dueDate ?? this.dueDate,
      isAutoBilled: isAutoBilled ?? this.isAutoBilled,
      nextBillingDate: nextBillingDate ?? this.nextBillingDate,
      billingFrequency: billingFrequency ?? this.billingFrequency,
      billingAmount: billingAmount ?? this.billingAmount,
      totalInstallments: totalInstallments ?? this.totalInstallments,
      paidInstallments: paidInstallments ?? this.paidInstallments,
      lastBilledDate: lastBilledDate ?? this.lastBilledDate,
      originalLoanAmount: originalLoanAmount ?? this.originalLoanAmount,
      remainingBalance: remainingBalance ?? this.remainingBalance,
      lastPaymentDate: lastPaymentDate ?? this.lastPaymentDate,
      lastPaymentAmount: lastPaymentAmount ?? this.lastPaymentAmount,
      originalTransactionId:
          originalTransactionId ?? this.originalTransactionId,
      isOriginalTransaction:
          isOriginalTransaction ?? this.isOriginalTransaction,
      exchangeId: exchangeId ?? this.exchangeId,
      purchaseCodeSkipped: purchaseCodeSkipped ?? this.purchaseCodeSkipped,
      taxAmount: taxAmount ?? this.taxAmount,
      numberOfItems: numberOfItems ?? this.numberOfItems,
      discountAmount: discountAmount ?? this.discountAmount,
      items: items ?? this.items,
      customerPhone: customerPhone ?? this.customerPhone,
      ticketName: ticketName ?? this.ticketName,
      tableId: tableId ?? this.tableId,
      agentId: agentId ?? this.agentId,
      attributedAgentUserId:
          attributedAgentUserId ?? this.attributedAgentUserId,
      agentCommissionType: agentCommissionType ?? this.agentCommissionType,
      agentCommissionValue: agentCommissionValue ?? this.agentCommissionValue,
      agentCommissionAmount:
          agentCommissionAmount ?? this.agentCommissionAmount,
      reviewedBy: reviewedBy ?? this.reviewedBy,
      reviewedAt: reviewedAt ?? this.reviewedAt,
      handoverBy: handoverBy ?? this.handoverBy,
      handoverAt: handoverAt ?? this.handoverAt,
      cashierName: cashierName ?? this.cashierName,
      deviceId: deviceId ?? this.deviceId,
      dataSource: dataSource ?? this.dataSource,
    );
  }
}
