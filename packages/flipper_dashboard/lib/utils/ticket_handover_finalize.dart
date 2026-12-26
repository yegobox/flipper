import 'package:flipper_dashboard/utils/sale_stock_deduction.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/ticket_handover_idempotency.dart';
import 'package:flipper_models/helpers/ticket_review_actions.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/sync/utils/rra_stock_reporting.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// The two ways to record a handover: [finalizeTicketHandover] with ticket
/// review on, [recordTicketHandover] with it off. A provider for tests.
final ticketHandoverProvider = Provider(
  (_) => (finalize: finalizeTicketHandover, record: recordTicketHandover),
);

/// Tickets being handed over here now, so a second tap never signs twice.
final Set<String> _handingOver = {};

const _stockAttempts = 3;

/// Ticket Review + Handover workflow: finalize a paid ticket at the Stock
/// Manager's handover step, with the work that was deferred from Pay.
///
/// In this order, so that nothing slow leaves a handed-over ticket open:
///
/// 1. sign with RRA, or send it to the computer that signs. When that fails it
///    throws and the ticket stays in `awaitingHandover`, to try again;
/// 2. complete the ticket ([recordTicketHandover]), then call [onCompleted];
/// 3. take out the stock, up to three times while nothing was taken;
/// 4. meanwhile print, when this computer signed: the customer is waiting;
/// 5. report the stock to RRA, without waiting for it. The computer that signs
///    reports it too, so this one does not when it sent the receipt away.
///
/// Returns false when the stock could not all be taken out; the ticket is
/// completed all the same.
///
/// A ticket signed by an earlier try is not signed or printed again, and lines
/// whose stock was taken out are skipped.
///
/// Only call this when `Setting.enableTicketReviewWorkflow` is on; when off,
/// the sale was already finalized at Pay.
Future<bool> finalizeTicketHandover({
  required BuildContext context,
  required ITransaction ticket,
  required String handoverByUserId,
  VoidCallback? onCompleted,
  CoreViewModel? viewModel,
  Future<void> Function()? recordHandover,
  Future<bool> Function(String transactionId)? signedByAnother,
  Duration stockRetryDelay = const Duration(milliseconds: 500),
}) async {
  if (!_handingOver.add(ticket.id)) return true;
  try {
    final capella = ProxyService.getStrategy(Strategy.capella);
    final branchId = ticket.branchId ?? ProxyService.box.getBranchId();
    final working =
        await capella.getTransaction(id: ticket.id, branchId: branchId) ??
        ticket;
    if (working.status == COMPLETE) {
      // Another till was first.
      onCompleted?.call();
      return true;
    }
    if (working.status != AWAITING_HANDOVER) {
      throw TicketHandoverNotRecordedException(working.id, working.status);
    }

    final items = await capella.transactionItems(
      transactionId: working.id,
      branchId: branchId,
      active: true,
    );
    final model = viewModel ?? CoreViewModel();

    var sentAway = false;
    Future<void> Function()? present;
    if (ticketHasFiscalInvoice(working)) {
      sentAway = await (signedByAnother ?? saleSignedByAnother)(working.id);
      talker.info(
        'Handover: skip RRA sign; fiscal invoice already on ${working.id} '
        '(invoice=${working.invoiceNumber} receipt=${working.receiptNumber})',
      );
    } else {
      // Signing puts the invoice number on [working] and saves it, for the
      // stock report below and for a later try.
      final signed = await model.finalizeSaleForHandover(
        transaction: working,
        context: context,
        items: items,
      );
      sentAway = signed.response.delegated;
      present = signed.present;
    }

    try {
      await (recordHandover ??
          () => recordTicketHandover(
            transactionId: working.id,
            handoverByUserId: handoverByUserId,
          ))();
    } catch (_) {
      // Signed, and a later try will not print it.
      await present?.call();
      rethrow;
    }
    onCompleted?.call();

    final stockTaken = _takeOutStock(
      model: model,
      sale: working,
      items: items,
      reportToRra: !sentAway,
      retryDelay: stockRetryDelay,
    );
    await present?.call();
    return await stockTaken;
  } finally {
    _handingOver.remove(ticket.id);
  }
}

/// Whether [transactionId] was sent to another computer to be signed.
Future<bool> saleSignedByAnother(
  String transactionId, {
  DelegationJobStore? store,
}) async {
  try {
    final jobs =
        store ??
        DittoDelegationJobStore(() => DittoService.instance.dittoInstance);
    final job = await jobs.read(transactionId);
    return job != null && !job.isPrintOnly;
  } catch (e) {
    talker.warning('Handover: could not read who signed $transactionId: $e');
    return false;
  }
}

/// Takes the stock of [sale] out. Never throws: the ticket is completed, and
/// there is no trying again from Tickets. Returns whether it worked.
Future<bool> _takeOutStock({
  required CoreViewModel model,
  required ITransaction sale,
  required List<TransactionItem> items,
  required bool reportToRra,
  required Duration retryDelay,
}) async {
  if (!ticketStockLinesNeedDeduction(items)) {
    talker.info(
      'Handover: skip stock deduct; lines already marked shipped for ${sale.id}',
    );
    return true;
  }
  final isProformaOrTraining =
      ProxyService.box.isProformaMode() || ProxyService.box.isTrainingMode();
  final receiptType = model
      .getFilterType(transactionType: sale.receiptType)
      .name;
  for (var attempt = 1; ; attempt++) {
    try {
      // A paid and reviewed sale is not held up by stock levels.
      if (reportToRra) {
        await runLocalStockDeductionThenScheduleRra(
          transactionItems: items,
          allowSellingBelowStock: true,
          isProformaOrTraining: isProformaOrTraining,
          transactionId: sale.id,
          transaction: sale,
          receiptType: receiptType,
          sarTyCd: resolveRraStockIoSarTyCd(receiptType: receiptType),
        );
      } else {
        await applyDeferredSaleStockDeduction(
          transactionItems: items,
          allowSellingBelowStock: true,
          isProformaOrTraining: isProformaOrTraining,
          transactionId: sale.id,
        );
        // Only the stock report reads it.
        getIt<LocalStorage>().remove(key: rraSaleStockSnapshotBoxKey(sale.id));
      }
      return true;
    } on StockDeductionException catch (e, s) {
      talker.error('Handover: stock of ${sale.id}, try $attempt: $e', s);
      // Trying again would take out twice what this try did take.
      if (attempt == _stockAttempts || e.taken.values.any((q) => q > 0)) {
        return false;
      }
      await Future<void>.delayed(retryDelay);
    } catch (e, s) {
      talker.error('Handover: stock of ${sale.id}, try $attempt: $e', s);
      if (attempt == _stockAttempts) return false;
      await Future<void>.delayed(retryDelay);
    }
  }
}
