import 'package:flipper_models/bulk_rra_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/data_connector_url.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';

Future<WhatsAppBranchClient> whatsappBranch() async {
  if (LocalMode.isOn)
    throw const WhatsAppSetupError('WhatsApp needs cloud sync.');
  final branch = ProxyService.box.getBranchId() ?? '';
  final base = await resolveDataConnectorBaseUrl(
    dataConnectorUrl: await resolveEbmDataConnectorUrl(),
  );
  if (ProxyService.box.getBranchId() != branch)
    throw const WhatsAppSetupError('Reopen WhatsApp for the selected branch.');
  return WhatsAppBranchClient(branch: branch, base: base);
}
