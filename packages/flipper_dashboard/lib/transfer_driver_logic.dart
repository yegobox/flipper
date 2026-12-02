import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';

/// A staff member who can carry transfers.
class TransferDriver {
  const TransferDriver({required this.userId, required this.name, this.phone});

  final String userId;
  final String name;
  final String? phone;

  /// Up to two initials for the avatar.
  String get initials {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.characters.first.toUpperCase();
    return (parts.first.characters.first + parts.last.characters.first)
        .toUpperCase();
  }
}

/// The sender-owned fields that put [driver] on a transfer, with a fresh
/// handover secret.
Map<String, dynamic> driverAssignmentFields(
  TransferDriver driver, {
  DateTime? at,
  String? secret,
}) => {
  'driverUserId': driver.userId,
  'driverName': driver.name,
  'driverAssignedAt': (at ?? DateTime.now().toUtc()).toIso8601String(),
  'handoverSecret': secret ?? newHandoverSecret(),
};

/// Whether [tenant] may carry transfers: the Driver user type, or an active
/// Driver permission in [accesses].
bool isTransferDriver(Tenant tenant, List<Access> accesses, DateTime now) {
  if ((tenant.type ?? '').trim().toLowerCase() == 'driver') return true;
  return accesses.any(
    (a) =>
        a.featureName == AppFeature.Driver &&
        a.status == 'active' &&
        (a.expiresAt == null || a.expiresAt!.isAfter(now)),
  );
}

/// Driver-side actions on a delivery. Each writes only driver-owned fields.
mixin TransferDriverLogic {
  DatabaseSyncInterface get _driverStore =>
      ProxyService.getStrategy(Strategy.capella);

  /// The business's staff who may carry transfers, by name.
  Future<List<TransferDriver>> loadTransferDrivers({
    required List<Tenant> roster,
  }) async {
    final now = DateTime.now();
    final seen = <String>{};
    final drivers = <TransferDriver>[];
    for (final tenant in roster) {
      final userId = tenant.userId?.trim() ?? '';
      if (userId.isEmpty || !seen.add(userId)) continue;
      List<Access> accesses = const [];
      try {
        accesses = await _driverStore.access(
          userId: userId,
          featureName: AppFeature.Driver,
          fetchRemote: false,
        );
      } catch (e) {
        talker.warning('Driver access lookup failed for $userId: $e');
      }
      if (!isTransferDriver(tenant, accesses, now)) continue;
      drivers.add(
        TransferDriver(
          userId: userId,
          name: (tenant.name ?? '').trim().isEmpty
              ? (tenant.phoneNumber ?? userId)
              : tenant.name!.trim(),
          phone: tenant.phoneNumber,
        ),
      );
    }
    drivers.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return drivers;
  }

  /// The driver has the goods and is on the way.
  Future<void> startDelivery(String requestId) =>
      _driverStore.updateStockRequestFields(
        requestId: requestId,
        fields: {'pickedUpAt': DateTime.now().toUtc().toIso8601String()},
      );

  /// The driver's phone saw the receiver accept the handover.
  Future<void> confirmDeliveredByDriver(String requestId) =>
      _driverStore.updateStockRequestFields(
        requestId: requestId,
        fields: {
          'driverConfirmedAt': DateTime.now().toUtc().toIso8601String(),
          'driverRequestDeliveryConfirmation': true,
        },
      );
}
