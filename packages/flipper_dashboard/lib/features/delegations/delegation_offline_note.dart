import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// Above Pay, and only when the computer that prints for this one is off. It
/// never holds up the sale.
class DelegationOfflineNote extends ConsumerWidget {
  const DelegationOfflineNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const nothing = SizedBox.shrink();
    if (!ref.watch(transactionDelegationEnabledProvider)) return nothing;
    final box = getIt<LocalStorage>();
    final branchId = box.getBranchId();
    final deviceId = box.selectedDelegationDeviceId();
    if (branchId == null || deviceId == null || deviceId.isEmpty) {
      return nothing;
    }
    final isOffline = ref.watch(
      printerStationsProvider(branchId).select(
        (stations) =>
            stations.value?.healthOf(deviceId) == StationHealth.offline,
      ),
    );
    if (!isOffline) return nothing;
    final l10n = context.flipperL10n;
    final name = box.readString(key: 'selectedDelegationDeviceName') ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          const Icon(
            Icons.schedule_rounded,
            size: 16,
            color: PosTokens.warnInk,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              l10n.delegationOfflineBeforePay(
                name.isEmpty ? l10n.delegationOtherComputer : name,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PosTokens.meta.copyWith(color: PosTokens.warnInk),
            ),
          ),
        ],
      ),
    );
  }
}
