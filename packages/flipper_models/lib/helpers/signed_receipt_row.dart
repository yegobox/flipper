import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';

/// The new row a copy (CS/CR) or refund (NR/TR) of [sale] is saved as, once
/// RRA signed it as receipt [usedInvcNo]: the sale's details, its own
/// receipt numbers and type.
ITransaction signedReceiptRow({
  required ITransaction sale,
  required String receiptType,
  required int usedInvcNo,

  /// Given for a receipt that may be saved twice (after a restart), so the
  /// second time finds the first row instead of adding another.
  String? rowId,
}) {
  final transaction = sale;
  final till = TillFallbacks.current;
  return ITransaction(
    id: rowId,
    agentId: transaction.agentId,
    originalTransactionId: transaction.id,
    isOriginalTransaction: false,
    receiptNumber: usedInvcNo,
    customerPhone: (transaction.customerPhone?.isNotEmpty ?? false)
        ? transaction.customerPhone!
        : till.customerPhone,
    totalReceiptNumber: usedInvcNo,
    // Use the invoice number actually consumed by saveSales (924 retries).
    invoiceNumber: usedInvcNo,
    customerName: (transaction.customerName?.isNotEmpty ?? false)
        ? transaction.customerName!
        : till.customerName,
    paymentType: transaction.paymentType,
    subTotal: transaction.subTotal,
    // Adding other fields from transaction object
    reference: transaction.reference,
    categoryId: transaction.categoryId,
    transactionNumber: transaction.transactionNumber,
    branchId: transaction.branchId,
    status: COMPLETE,
    transactionType: receiptType,
    receiptType: receiptType,
    cashReceived: transaction.cashReceived,
    customerChangeDue: transaction.customerChangeDue,
    createdAt: transaction.createdAt ?? DateTime.now().toUtc(),
    updatedAt: transaction.updatedAt,
    customerId: transaction.customerId,
    customerType: transaction.customerType,
    note: transaction.note,
    lastTouched: transaction.lastTouched,
    ticketName: transaction.ticketName,
    supplierId: transaction.supplierId,
    ebmSynced: true,
    isIncome: transaction.isIncome,
    isExpense: transaction.isExpense,
    isRefunded: transaction.isRefunded,
    customerTin: (transaction.customerTin?.isNotEmpty ?? false)
        ? transaction.customerTin
        : till.customerTin,
    remark: transaction.remark,
    customerBhfId: transaction.customerBhfId,
    sarTyCd: transaction.sarTyCd,
    taxAmount: transaction.taxAmount,
  );
}
