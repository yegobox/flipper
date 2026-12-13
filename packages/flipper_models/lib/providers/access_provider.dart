import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/agent_session_helper.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:flutter/foundation.dart'
    hide
        Category; // visibleForTesting; kDebugMode for the commented-out bypass in featureAccess
part 'access_provider.g.dart';

@riverpod
Future<bool> isAdmin(
  Ref ref,
  String userId, {
  required String featureName,
}) async {
  return await ProxyService.strategy.isAdmin(
    userId: userId,
    appFeature: featureName,
  );
}

@riverpod
Future<List<Access>> userAccesses(
  Ref ref,
  String userId, {
  required String featureName,
}) async {
  // Same rows strategy.access returns (allAccess filtered by feature), but
  // derived from [allAccessesProvider] so one lookup serves every feature and
  // invalidating allAccesses refreshes these too.
  final accesses = await ref.watch(allAccessesProvider(userId).future);
  return accesses.where((a) => a.featureName == featureName).toList();
}

@riverpod
Future<List<Access>> allAccesses(Ref ref, String userId) async {
  return await ProxyService.strategy.allAccess(userId: userId);
}

/// Whether [userId] is an Admin (User Management user type) of the business
/// the session is signed into. Admins run the business, so [featureAccess] and
/// [featureViewAccess] grant them every module whatever the permission matrix
/// says — create_agent leaves modules at "No Access" when an owner only picks
/// the Admin type, which hid Payments and blocked ticket review/handover.
bool _isBusinessAdminUserType(Ref ref, String userId) {
  final accesses = ref.watch(allAccessesProvider(userId)).value ?? [];
  if (accesses.isEmpty) return false;
  return isAdminUserType(
    accesses,
    businessId: ProxyService.box.getBusinessId(),
    now: DateTime.now(),
  );
}

/// Public form of [_isBusinessAdminUserType] for non-generated providers.
bool isBusinessAdminUserType(Ref ref, String userId) =>
    _isBusinessAdminUserType(ref, userId);

@riverpod
Future<Tenant?> tenant(Ref ref, String userId) async {
  return await ProxyService.strategy.tenant(userId: userId, fetchRemote: false);
}

@riverpod
bool featureAccess(
  Ref ref, {
  required String userId,
  required String featureName,
}) {
  try {
    final accesses =
        ref
            .watch(userAccessesProvider(userId, featureName: featureName))
            .value ??
        [];
    final now = DateTime.now();

    if (isCommissionOnlySession()) {
      return featureName == AppFeature.Commission;
    }
    if (_isBusinessAdminUserType(ref, userId)) return true;
    // TEMP (local QA only): disabled so real Access grants are enforced in
    // debug builds while testing the Ticket Review + Handover permission
    // gating. Restore this bypass before committing — other debug-mode
    // workflows in this app rely on it.
    // if (kDebugMode) {
    //   return true;
    // }
    if (accesses.isEmpty) {
      talker.info(
        "Access DENIED for userId: $userId, feature: $featureName (no access records)",
      );
      return false; // Deny access if no accesses exist
    }

    final granted = accesses.any(
      (access) =>
          access.featureName == featureName &&
          (_capitalize(access.accessLevel) == "Write" ||
              _capitalize(access.accessLevel) == "Admin") &&
          access.status == 'active' &&
          (access.expiresAt == null || access.expiresAt!.isAfter(now)),
    );

    if (granted) {
      talker.info(
        "Access GRANTED for userId: $userId, feature: $featureName | Accesses: ${accesses.map((a) => '{id: ${a.id}, status: ${a.status}, expiresAt: ${a.expiresAt}}').toList()}",
      );
    } else {
      talker.info(
        "Access DENIED for userId: $userId, feature: $featureName | Accesses: ${accesses.map((a) => '{id: ${a.id}, status: ${a.status}, expiresAt: ${a.expiresAt}}').toList()}",
      );
    }

    return granted;
  } catch (e, s) {
    talker.error(e, s);
    return false; // Ensure fail-safe denial
  }
}

/// True when the user has ANY active, non-expired grant for [featureName]
/// (read / read_write / write / admin) — i.e. the user may VIEW the feature.
///
/// Contrast with [featureAccess], which requires write/admin (may EDIT). Gate a
/// feature's tile/screen *visibility* on this so read-only staff can see it;
/// every mutating action inside that screen must still gate on [featureAccess].
/// Fails closed (denies view) on error so a lookup failure never leaks a screen.
@riverpod
bool featureViewAccess(
  Ref ref, {
  required String userId,
  required String featureName,
}) {
  try {
    final accesses =
        ref
            .watch(userAccessesProvider(userId, featureName: featureName))
            .value ??
        [];
    final now = DateTime.now();

    if (isCommissionOnlySession()) {
      return featureName == AppFeature.Commission;
    }

    return viewAccessFromRows(
      accesses,
      featureName: featureName,
      isBusinessAdmin: _isBusinessAdminUserType(ref, userId),
      now: now,
    );
  } catch (e, s) {
    talker.error(e, s);
    return false; // Fail-safe: deny view on error
  }
}

/// Features whose grant takes something away from the user instead of giving
/// them a module. Holding [AppFeature.HideStockQuantity] means "don't show
/// this user stock numbers", so the Admin shortcut must never grant these:
/// it hid stock quantities on every Admin's POS cards.
const Set<String> restrictionFeatures = {AppFeature.HideStockQuantity};

/// The [featureViewAccess] decision once the rows are loaded: Admins see every
/// module except a restriction, which needs its own active grant like anyone.
@visibleForTesting
bool viewAccessFromRows(
  List<Access> accesses, {
  required String featureName,
  required bool isBusinessAdmin,
  required DateTime now,
}) {
  if (isBusinessAdmin && !restrictionFeatures.contains(featureName)) {
    return true;
  }
  // Any active, non-expired grant for this feature counts as at least read.
  return accesses.any(
    (access) =>
        access.featureName == featureName &&
        access.status == 'active' &&
        (access.expiresAt == null || access.expiresAt!.isAfter(now)),
  );
}

/// True when [accesses] holds an active, non-expired row at [accessLevel].
///
/// For an admin check, a row whose userType is Admin also counts: the User
/// Management "Admin" user type is stamped on every access row (including the
/// `general` row create_agent writes), so it grants admin rights without
/// needing a module set to the admin level.
@visibleForTesting
bool hasAccessLevel(List<Access> accesses, String accessLevel, DateTime now) {
  final level = accessLevel.toLowerCase();
  final isAdminCheck = level == AccessLevel.ADMIN;
  return accesses.any(
    (access) =>
        access.status == 'active' &&
        (access.expiresAt == null || access.expiresAt!.isAfter(now)) &&
        (access.accessLevel?.toLowerCase() == level ||
            (isAdminCheck &&
                access.userType?.toLowerCase() == AccessLevel.ADMIN)),
  );
}

/// True when [accesses] holds an active, non-expired row for [businessId]
/// whose userType is Admin. Keyed on the user type only: a cashier given the
/// admin level on one module is not an Admin. Rows from the user's other
/// businesses never count, and with no [businessId] nothing does.
@visibleForTesting
bool isAdminUserType(
  List<Access> accesses, {
  required String? businessId,
  required DateTime now,
}) {
  if (businessId == null || businessId.isEmpty) return false;
  return accesses.any(
    (access) =>
        access.businessId == businessId &&
        access.status == 'active' &&
        (access.expiresAt == null || access.expiresAt!.isAfter(now)) &&
        access.userType?.toLowerCase() == AccessLevel.ADMIN,
  );
}

/// this check if a user has one accessLevel required to grant him access regardles of the feature
/// e.g if a fature Requires Write, or Admin it will check if a user has these permission in one of the feature and grant them access
/// to whatever he is trying to access
@riverpod
bool featureAccessLevel(
  Ref ref, {
  required String userId,
  required String accessLevel,
}) {
  try {
    final accesses = ref.watch(allAccessesProvider(userId)).value ?? [];
    final now = DateTime.now();
    final granted = hasAccessLevel(accesses, accessLevel, now);
    final accessLevelCounts = <String, int>{};
    final userTypeCounts = <String, int>{};

    for (final access in accesses) {
      final accessLevelKey = access.accessLevel ?? 'null';
      final userTypeKey = access.userType ?? 'null';
      accessLevelCounts[accessLevelKey] =
          (accessLevelCounts[accessLevelKey] ?? 0) + 1;
      userTypeCounts[userTypeKey] = (userTypeCounts[userTypeKey] ?? 0) + 1;
    }

    if (granted) {
      talker.info(
        "AccessLevel GRANTED for userId: $userId, accessLevel: $accessLevel | total records: ${accesses.length}, access levels: $accessLevelCounts, user types: $userTypeCounts",
      );
    } else {
      talker.info(
        "AccessLevel DENIED for userId: $userId, accessLevel: $accessLevel | total records: ${accesses.length}, access levels: $accessLevelCounts, user types: $userTypeCounts",
      );
    }

    return granted;
  } catch (e, s) {
    talker.error(e, s);
    return false; // Ensure fail-safe denial
  }
}

/// "write" -> "Write". Was Amplify's `String.capitalized`; kept so the access
/// level comparison above reads the same after Amplify's removal.
String? _capitalize(String? value) {
  if (value == null || value.isEmpty) return value;
  return value[0].toUpperCase() + value.substring(1).toLowerCase();
}
