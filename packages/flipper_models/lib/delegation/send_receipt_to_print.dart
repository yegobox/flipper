import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/receipt_snapshot.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:uuid/uuid.dart';

/// Asks another computer to print a small test page, [from] this one.
Future<DelegationJob> sendTestPrint({
  required DelegationJobStore store,
  required String toDeviceId,
  required String branchId,
  required String from,
  DateTime? now,
}) async {
  final sentAt = (now ?? DateTime.now()).toIso8601String();
  final id = const Uuid().v4();
  final job = DelegationJob({
    '_id': id,
    'id': id,
    'kind': DelegationJob.printKind,
    'test': true,
    'status': DelegationJob.printQueued,
    'transactionId': id,
    'branchId': branchId,
    'receiptType': 'TEST',
    'delegatedAt': sentAt,
    'updatedAt': sentAt,
    'customerName': from,
    'isAutoPrint': true,
    'subTotal': 0,
    'paymentType': '',
    'selectedDelegationDeviceId': toDeviceId,
    ...DelegationJob.freshStep(sentAt),
  });
  await store.sendToPrint(job);
  return job;
}

/// Asks another computer to print a receipt that is finished here: signed with
/// RRA by this computer ([reply]), or a plain one of a shop not on EBM (no
/// [reply]). That computer never contacts RRA and never changes the sale, so
/// sending one again is always safe.
///
/// Sends what the receipt says, not the finished PDF, which is about 1 MB.
Future<DelegationJob> sendReceiptToPrint({
  required DelegationJobStore store,
  required String toDeviceId,
  required String branchId,
  required String? businessId,
  required ITransaction transaction,
  required List<TransactionItem> transactionItems,
  required String receiptType,
  RwApiResponse? reply,
  int? originalInvoiceNumber,

  /// The row this receipt was signed for, when that is not the sale itself.
  String? receiptRowId,
  DateTime? now,
}) async {
  if (transactionItems.isEmpty) {
    throw const DelegationNotSentException.notSentToPrint();
  }
  final at = now ?? DateTime.now();
  final sentAt = at.toIso8601String();
  final id = const Uuid().v4();
  final doc = <String, dynamic>{
    // Its own id: the sale's id belongs to the job that signs it.
    '_id': id,
    'id': id,
    'kind': DelegationJob.printKind,
    'status': DelegationJob.printQueued,
    'transactionId': transaction.id,
    'branchId': branchId,
    'receiptType': receiptType,
    'delegatedAt': sentAt,
    'updatedAt': sentAt,
    'customerName': transaction.customerName,
    'customerTin': transaction.customerTin,
    'customerBhfId': transaction.customerBhfId,
    'isAutoPrint': true,
    'subTotal': transaction.subTotal,
    'paymentType': transaction.paymentType ?? 'CASH',
    'selectedDelegationDeviceId': toDeviceId,
    'additionalData': {
      'originalInvoiceNumber': originalInvoiceNumber,
      'businessId': businessId,
      ...await receiptSnapshot(transaction, transactionItems),
    },
    ...DelegationJob.freshStep(sentAt),
    'receiptRowId': receiptRowId,
  };
  if (reply != null) {
    doc.addAll(DelegationJob(doc).signedFields(reply, at: at));
  }
  final job = DelegationJob(doc);
  await store.sendToPrint(job);
  return job;
}
