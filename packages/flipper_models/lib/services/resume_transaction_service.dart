import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/sale_device_id.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/ticket_resume_guard.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';

/// Resumes a parked POS sale on Capella (Ditto) with a minimal write path.
///
/// [takeOver] resumes a ticket another till has open (PENDING there) — only
/// after the operator confirmed it in the Tickets list.
class ResumeTransactionService {
  static Future<void> resume({
    required ITransaction ticket,
    required String branchId,
    required String agentId,
    bool takeOver = false,
  }) async {
    talker.info('resume (Capella fast) txn=${ticket.id}');

    // The list that offered the ticket can be behind, so ask the row itself.
    // Opened again, a paid ticket would have to be paid and reviewed again,
    // although its receipt may be signed.
    final capella = ProxyService.getStrategy(Strategy.capella);
    final stored = await capella.getTransaction(
      id: ticket.id,
      branchId: ticket.branchId ?? branchId,
    );
    if (ticketIsPaidForGood(stored?.status ?? ticket.status)) {
      throw TicketAlreadyPaidException(ticket.id);
    }

    final saleDeviceId = await resolveSaleDeviceId();
    ticket.status = PENDING;
    ticket.agentId = agentId;
    ticket.deviceId = saleDeviceId;

    await capella.resumeSaleTicketFast(
      ticket: ticket,
      agentId: agentId,
      deviceId: saleDeviceId,
      branchId: branchId,
      takeOver: takeOver,
    );
  }
}
