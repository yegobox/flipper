import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_services/proxy.dart';

/// Hands [transaction] to the computer chosen in settings, which signs it with
/// RRA and prints it. The caller has checked that sending is on and that a
/// computer is chosen. Not used when fulfilling an incoming job
/// (`allowDelegationFallback` is false on `TaxController.printReceipt`).
Future<ReceiptHandleResult> sendSaleToAnotherComputer({
  required ITransaction transaction,
  required String receiptType,
  String? purchaseCode,
  required String salesSttsCd,
  int? originalInvoiceNumber,
  String? sarTyCd,
  required List<TransactionItem> transactionItems,
  required bool skiGenerateRRAReceiptSignature,
  void Function()? onSuccess,
}) async {
  if (skiGenerateRRAReceiptSignature) throw 'Invalid action';
  if (transactionItems.isEmpty) {
    throw Exception(
      'Cannot delegate: cart has no line items to send to the printer device.',
    );
  }

  final till = TillFallbacks.current;
  final itemSnapshots = <Map<String, dynamic>>[];
  for (final item in transactionItems) {
    itemSnapshots.add(
      await TransactionItemDittoAdapter.instance.toDittoDocument(item),
    );
  }
  final transactionSnapshot = await ITransactionDittoAdapter.instance
      .toDittoDocument(transaction);

  await ProxyService.getStrategy(Strategy.capella).createDelegation(
    transactionId: transaction.id,
    branchId: transaction.branchId!,
    selectedDelegationDeviceId: ProxyService.box.selectedDelegationDeviceId(),
    receiptType: receiptType,
    customerName: transaction.customerName,
    customerTin: transaction.customerTin,
    customerBhfId: transaction.customerBhfId,
    isAutoPrint: ProxyService.box.isAutoPrintEnabled(),
    subTotal: transaction.subTotal,
    paymentType: transaction.paymentType,
    additionalData: {
      'salesSttsCd': salesSttsCd,
      'purchaseCode': purchaseCode,
      'originalInvoiceNumber': originalInvoiceNumber,
      'sarTyCd': sarTyCd,
      'businessId': ProxyService.box.getBusinessId(),
      'items': transactionItems.map((item) => item.id).toList(),
      'itemSnapshots': itemSnapshots,
      'transactionSnapshot': transactionSnapshot,
      // What this till would have used; the other one serves someone
      // else.
      'till': TillFallbacks(
        customerName: till.customerName,
        customerPhone: till.customerPhone,
        customerTin: till.customerTin,
        purchaseCode: till.purchaseCode,
        refundReason: till.refundReason,
        paymentTypeCode: till.paymentTypeCode,
      ).toJson(),
      'senderCompletesSale': true,
    },
  );

  // Nothing was signed here, so there is no receipt to hand back.
  onSuccess?.call();
  return (
    response: RwApiResponse(
      resultCd: "000",
      resultMsg: "Delegated",
      delegated: true,
    ),
    bytes: null,
    presentationReceipt: null,
    deferredPersist: null,
  );
}
