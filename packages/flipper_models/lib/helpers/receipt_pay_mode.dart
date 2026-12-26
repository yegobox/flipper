import 'package:flipper_models/db_model_export.dart';

/// The tender printed on a receipt: the latest payment row, else the sale's
/// own [ITransaction.paymentType].
///
/// Bar and hotel file and print the receipt before their payment rows are
/// written, so the rows are still empty then; falling straight back to CASH
/// printed every MoMo and card table as a cash sale.
String receiptPayMode(
  List<TransactionPaymentRecord> paymentTypes,
  ITransaction transaction,
) {
  final method = paymentTypes.isNotEmpty
      ? paymentTypes.last.paymentMethod
      : transaction.paymentType;
  return (method == null || method.trim().isEmpty ? 'CASH' : method)
      .toPaymentType();
}
