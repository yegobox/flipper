import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_mode.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// The computer chosen in settings. Invalidated when another one is chosen.
final delegationTargetProvider =
    Provider.autoDispose<({String id, String name})?>((ref) {
      final box = getIt<LocalStorage>();
      final id = box.selectedDelegationDeviceId();
      if (id == null || id.isEmpty) return null;
      final name = box.readString(key: 'selectedDelegationDeviceName');
      return (id: id, name: name ?? '');
    });

/// The computer that signs for this one, or null when this one signs itself.
/// Invalidated when the choice changes.
final signsElsewhereProvider =
    Provider.autoDispose<({String id, String name})?>(
      (ref) =>
          DelegationMode.of(getIt<LocalStorage>()) ==
              DelegationMode.signAndPrint
          ? ref.watch(delegationTargetProvider)
          : null,
    );

/// Whether this shop exchanges items. An exchange is always signed on the
/// device it is made on, also when another one signs the sales.
final exchangesSignHereProvider =
    NotifierProvider.autoDispose<ExchangesSignHere, bool>(
      ExchangesSignHere.new,
    );

class ExchangesSignHere extends Notifier<bool> {
  @override
  bool build() {
    if (!getIt.isRegistered<SettingsService>()) return false;
    final settings = getIt<SettingsService>();
    // Stays while the service tells its listeners. One that leaves then makes
    // the service throw, and the setting being changed is not saved.
    void follow() => state = settings.enableSaleExchange;
    settings.addListener(follow);
    ref.onDispose(() => settings.removeListener(follow));
    return settings.enableSaleExchange;
  }
}

/// Above Pay, and only when the computer that prints for this one is off. It
/// never holds up the sale.
class DelegationOfflineNote extends ConsumerWidget {
  const DelegationOfflineNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const nothing = SizedBox.shrink();
    if (!ref.watch(transactionDelegationEnabledProvider)) return nothing;
    final branchId = getIt<LocalStorage>().getBranchId();
    final target = ref.watch(delegationTargetProvider);
    if (branchId == null || target == null) return nothing;
    final isOffline = ref.watch(
      printerStationsProvider(branchId).select(
        (stations) =>
            stations.value?.healthOf(target.id) == StationHealth.offline,
      ),
    );
    if (!isOffline) return nothing;
    final l10n = context.flipperL10n;
    final name = target.name;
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
