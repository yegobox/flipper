import 'package:flipper_models/bulk_rra_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/data_connector_url.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';

/// A client for [branchId]'s WhatsApp routes on the data-connector.
///
/// The caller names the branch (a ticket's branch, or the one a screen was
/// opened for) so a branch switch mid-request never sends through another
/// branch's number. Throws [WhatsAppSetupError] in Local mode or without a
/// branch; resolving the connector is bounded so no caller can hang on it.
Future<WhatsAppBranchClient> whatsappBranch({required String branchId}) async {
  if (LocalMode.isOn) {
    throw const WhatsAppSetupError(WhatsAppSetupErrorCode.needsCloud);
  }
  if (branchId.isEmpty) {
    throw const WhatsAppSetupError(WhatsAppSetupErrorCode.noBranch);
  }
  final base = await () async {
    return resolveDataConnectorBaseUrl(
      dataConnectorUrl: await resolveEbmDataConnectorUrl(),
    );
  }().timeout(const Duration(seconds: 15));
  return WhatsAppBranchClient(branch: branchId, base: base);
}
