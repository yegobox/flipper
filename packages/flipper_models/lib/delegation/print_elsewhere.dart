import 'package:flipper_models/db_model_export.dart';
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
  /// Returns whether it was sent.
  ///
  /// When it was not, a copy or refund throws, as its screen offers Print
  /// again. A sale is already signed and must not look failed, so the till is
  /// told instead, with a way to try again.
  Future<bool> send({
    required String toDeviceId,
    required ITransaction transaction,
    required List<TransactionItem> transactionItems,
    required String receiptType,
    RwApiResponse? reply,
    Receipt? receipt,
    int? originalInvoiceNumber,
  }) async {
    final box = getIt<LocalStorage>();
    // The other computer rebuilds the receipt from the reply, which only
    // knows its invoice number when it came straight from signing.
    if (reply != null) reply.usedInvcNo ??= receipt?.invcNo;

    Future<void> attempt() async {
      final job = await sendReceiptToPrint(
        store:
            store ??
            DittoDelegationJobStore(() => DittoService.instance.dittoInstance),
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
      EventBus().fire(
        ReceiptSentAwayEvent(jobId: job.id, toDeviceId: toDeviceId),
      );
    }

    try {
      await attempt();
      return true;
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
      return false;
    }
  }
}
