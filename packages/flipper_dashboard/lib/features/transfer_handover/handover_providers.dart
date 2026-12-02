import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_models/providers/branch_by_id_provider.dart';
import 'package:flipper_models/view_models/flipperBaseModel.dart';
import 'package:flipper_services/constants.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';

/// The signed-in user's id, or '' when nobody is.
final handoverUserIdProvider = Provider<String>(
  (ref) => ref.watch(branchServicesProvider).box.getUserId() ?? '',
);

/// Transfers the signed-in driver carries, newest first, from any branch.
final driverDeliveriesProvider = StreamProvider.autoDispose
    .family<List<InventoryRequest>, String>((ref, driverUserId) {
      if (driverUserId.isEmpty) return Stream.value(const []);
      return ref
          .watch(branchServicesProvider)
          .strategy
          .requestsStreamForDriver(driverUserId: driverUserId);
    });

/// One of the driver's deliveries, live (handover lands here over Ditto).
final driverDeliveryProvider = Provider.autoDispose
    .family<AsyncValue<InventoryRequest?>, ({String driver, String id})>((
      ref,
      key,
    ) {
      return ref
          .watch(driverDeliveriesProvider(key.driver))
          .whenData((list) => list.where((r) => r.id == key.id).firstOrNull);
    });

/// A branch's display name, or null while loading / unknown.
final transferBranchNameProvider = Provider.autoDispose
    .family<String?, String?>((ref, branchId) {
      if (branchId == null || branchId.isEmpty) return null;
      return ref.watch(branchByIdProvider(branchId: branchId)).value?.name;
    });

class _DriverLoader with TransferDriverLogic {
  _DriverLoader(this.transferStore);

  @override
  final DatabaseSyncInterface transferStore;
}

/// Staff of this business who may carry transfers.
final transferDriversProvider =
    FutureProvider.autoDispose<List<TransferDriver>>((ref) async {
      final services = ref.watch(branchServicesProvider);
      final roster = await FlipperBaseModel.fetchStaffRoster(
        businessId: services.box.getBusinessId(),
      );
      return _DriverLoader(
        services.strategy,
      ).loadTransferDrivers(roster: roster.tenants);
    });

/// Who may skip a driver handover: a business Admin, or Admin level on Orders
/// or Inventory.
final canOverrideHandoverProvider = Provider.autoDispose<bool>((ref) {
  final uid = ref.watch(handoverUserIdProvider);
  if (uid.isEmpty) return false;
  if (isBusinessAdminUserType(ref, uid)) return true;
  final accesses = ref.watch(allAccessesProvider(uid)).value ?? const [];
  final now = DateTime.now();
  return accesses.any(
    (a) =>
        (a.featureName == AppFeature.Orders ||
            a.featureName == AppFeature.Inventory) &&
        a.status == 'active' &&
        (a.expiresAt == null || a.expiresAt!.isAfter(now)) &&
        a.accessLevel?.toLowerCase() == AccessLevel.ADMIN,
  );
});
