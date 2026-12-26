import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/delegation_mode.dart';
import 'package:flipper_models/delegation/send_receipt_to_print.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// Sends this computer's finished receipts to the one chosen in settings, when
/// it is set to [DelegationMode.printOnly].
class PrintElsewhere {
  const PrintElsewhere({this.store});

  final DelegationJobStore? store;

  /// The computer that prints [transaction]'s receipt, or null when this one
  /// does.
  String? deviceFor(ITransaction transaction) {
    // A receipt another till sent here is printed here.
    if (TillFallbacks.isForAnotherTill) return null;
    // An exchange is written once both its receipts are done on this computer.
    if (transaction.exchangeId != null) return null;
    final box = getIt<LocalStorage>();
    if (DelegationMode.of(box) != DelegationMode.printOnly) return null;
    final device = box.selectedDelegationDeviceId();
    return device == null || device.isEmpty ? null : device;
  }

  /// Sends the receipt and tells the till, which follows it from there.
  ///
  /// When it was not, a copy or refund throws, as its screen offers Print
  /// again. A sale is already signed and must not look failed, so the till is
  /// told instead, with a way to try again.
  Future<void> send({
    required String toDeviceId,
    required ITransaction transaction,
    required List<TransactionItem> transactionItems,
    required String receiptType,
    RwApiResponse? reply,
    Receipt? receipt,
    int? originalInvoiceNumber,

    /// Runs once it is sent, also when that took Send again.
    Future<void> Function()? onSent,
  }) async {
    final box = getIt<LocalStorage>();
    // The other computer rebuilds the receipt from the reply, which only
    // knows its invoice number when it came straight from signing.
    if (reply != null) reply.usedInvcNo ??= receipt?.invcNo;

    // Made once: by the time of Send again this till may serve someone else.
    DelegationJob? made;
    Future<void> attempt() async {
      final job = made ??= await receiptPrintJob(
        toDeviceId: toDeviceId,
        branchId: transaction.branchId ?? box.getBranchId()!,
        businessId: box.getBusinessId(),
        transaction: transaction,
        transactionItems: transactionItems,
        receiptType: receiptType,
        reply: reply,
        receiptRowId: receipt?.transactionId,
        originalInvoiceNumber: originalInvoiceNumber,
      );
      final to =
          store ??
          DittoDelegationJobStore(() => DittoService.instance.dittoInstance);
      await to.sendToPrint(job);
      EventBus().fire(
        ReceiptSentAwayEvent(jobId: job.id, toDeviceId: toDeviceId),
      );
      try {
        await onSent?.call();
      } catch (e, s) {
        // It is on its way; failing here would send it twice.
        talker.error('[delegation] ${job.key} sent, not noted: $e', s);
      }
    }

    try {
      await attempt();
    } catch (e, s) {
      talker.error('[delegation] ${transaction.id} not sent to print: $e', s);
      if (printFailureFollowsSigning(receiptType)) rethrow;
      EventBus().fire(
        ReceiptSentAwayEvent(
          jobId: null,
          toDeviceId: toDeviceId,
          sendAgain: attempt,
        ),
      );
    }
  }
}
