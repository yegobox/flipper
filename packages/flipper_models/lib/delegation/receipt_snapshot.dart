import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';

/// What another computer needs to lay out this receipt before the sale itself
/// has synced there.
Future<Map<String, dynamic>> receiptSnapshot(
  ITransaction transaction,
  List<TransactionItem> items,
) async {
  final till = TillFallbacks.current;
  return {
    'items': [for (final item in items) item.id],
    'itemSnapshots': [
      for (final item in items)
        await TransactionItemDittoAdapter.instance.toDittoDocument(item),
    ],
    'transactionSnapshot': await ITransactionDittoAdapter.instance
        .toDittoDocument(transaction),
    // What this till would have used; the other one serves someone else.
    'till': TillFallbacks(
      customerName: till.customerName,
      customerPhone: till.customerPhone,
      customerTin: till.customerTin,
      purchaseCode: till.purchaseCode,
      refundReason: till.refundReason,
      paymentTypeCode: till.paymentTypeCode,
    ).toJson(),
  };
}
