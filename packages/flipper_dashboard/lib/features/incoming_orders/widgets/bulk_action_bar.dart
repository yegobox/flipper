import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/selection_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class BulkActionBar extends HookConsumerWidget with StockRequestApprovalLogic {
  const BulkActionBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedIds = ref.watch(selectionProvider);
    final canManageOrders = ref.watch(sideMenuShowIncomingOrdersProvider);

    if (selectedIds.isEmpty || !canManageOrders) {
      return const SizedBox.shrink();
    }

    final l10n = context.flipperL10n;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        color: OmTokens.surface,
        border: const Border(top: BorderSide(color: OmTokens.line)),
        boxShadow: OmTokens.shadowSm,
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: OmTokens.accentWash,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                l10n.incomingOrdersSelectedCount(selectedIds.length),
                style: OmTokens.text(
                  color: OmTokens.accentStrong,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: () {
                ref.read(selectionProvider.notifier).deselectAll();
              },
              child: Text(
                l10n.cancel,
                style: OmTokens.text(
                  color: OmTokens.ink2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: () async {
                if (!ref.read(sideMenuShowIncomingOrdersProvider)) {
                  showCustomSnackBarUtil(
                    context,
                    l10n.incomingOrdersNoApprovePermission,
                    backgroundColor: Colors.red,
                  );
                  return;
                }
                // Run the real approval for each request, one at a time: it
                // moves the stock and reports to RRA. Setting the status alone
                // left every bulk-approved order with no stock moved.
                for (final id in List.of(selectedIds)) {
                  if (!context.mounted) break;
                  final request = (await ProxyService.getStrategy(
                    Strategy.capella,
                  ).requests(requestId: id)).firstOrNull;
                  if (request == null || !context.mounted) continue;
                  try {
                    await approveRequest(request: request, context: context);
                  } catch (_) {
                    // approveRequest already showed the error; go on.
                  }
                }
                ref.read(selectionProvider.notifier).deselectAll();
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: OmTokens.greenStrong,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OmTokens.radiusSm),
                ),
              ),
              icon: const Icon(Icons.check, size: 18),
              label: Text(l10n.incomingOrdersApprove),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: () async {
                for (final id in selectedIds) {
                  await ProxyService.getStrategy(
                    Strategy.capella,
                  ).updateStockRequest(
                    stockRequestId: id,
                    status: RequestStatus.rejected,
                  );
                }
                ref.read(selectionProvider.notifier).deselectAll();
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: OmTokens.red,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OmTokens.radiusSm),
                ),
              ),
              icon: const Icon(Icons.close, size: 18),
              label: Text(l10n.incomingOrdersReject),
            ),
          ],
        ),
      ),
    );
  }
}
