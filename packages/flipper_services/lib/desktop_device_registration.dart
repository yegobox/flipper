import 'dart:async';
import 'dart:io';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_services/Miscellaneous.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/login_event.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:uuid/uuid.dart';

/// Keeps this computer on one row of `devices`, which other tills pick to print
/// on.
///
/// The row is found by the id saved on this computer and never by user: several
/// computers can be signed in as the same person, and two computers with one id
/// would both sign the receipts sent to it.
class DesktopDeviceRegistration {
  DesktopDeviceRegistration({
    LocalStorage? box,
    DatabaseSyncInterface? db,
    Future<String> Function()? version,
  }) : _box = box ?? getIt<LocalStorage>(),
       _db = db ?? getIt<SyncStrategy>(instanceName: 'strategy').current,
       _version = version ?? CoreMiscellaneous.getDeviceVersionStatic;

  final LocalStorage _box;
  final DatabaseSyncInterface _db;
  final Future<String> Function() _version;

  static const _idKey = 'thisDeviceId';

  /// Startup and login both register. Side by side, neither saw the other's
  /// new id, and the computer got two rows.
  static Future<void> _last = Future.value();

  /// A test with a clock of its own cannot wait for one that had another.
  @visibleForTesting
  static void debugReset() => _last = Future.value();

  /// Saves this computer's row for the open branch. Also brings back a row
  /// someone removed while the computer is still in use. Never throws.
  Future<void> register() => _next(_register);

  /// Leaves the id to the other computer that uses it too.
  Future<void> takeNewId() => _next(() async {
    await _box.writeString(key: _idKey, value: const Uuid().v4());
    await _register();
  });

  Future<void> _next(Future<void> Function() work) =>
      _last = _last.then((_) async {
        try {
          // One that hangs must not hold up the ones after it.
          await work().timeout(const Duration(seconds: 30));
        } catch (e, s) {
          talker.warning('[device] this computer was not registered: $e', s);
        }
      });

  Future<void> _register() async {
    final userId = _box.getUserId();
    final businessId = _box.getBusinessId();
    final branchId = _box.getBranchId();
    if (userId == null || businessId == null || branchId == null) return;

    var id = _box.getThisDeviceId();
    String? name;
    if (id == null) {
      id = const Uuid().v4();
      // First: a save that fails must not leave a row nobody owns.
      await _box.writeString(key: _idKey, value: id);
    } else {
      // In the whole business, so the name survives a move to another branch.
      final known = await _db.getDevices(businessId: businessId);
      name = known.where((d) => d.id == id).firstOrNull?.friendlyName;
    }
    await _db.upsertDevice(
      Device(
        id: id,
        pubNubPublished: false,
        branchId: branchId,
        businessId: businessId,
        defaultApp: _box.getDefaultApp() ?? 'POS',
        phone: _box.getUserPhone() ?? '',
        userId: userId,
        deviceName: Platform.operatingSystem,
        deviceVersion: await _version(),
        friendlyName: name,
      ),
    );
  }
}

/// Saves the phone a QR login ended on. Never a computer: `create` finds the
/// row by user, which gave a computer the id of another one of the same person.
Future<void> savePhoneAfterQrLogin(
  LoginData login, {
  required DatabaseSyncInterface db,
  required Future<String?> Function() version,
  @visibleForTesting bool? isPhone,
}) async {
  if (!(isPhone ?? (Platform.isAndroid || Platform.isIOS))) return;
  final known = await db.getDevice(
    phone: login.phone,
    linkingCode: login.linkingCode,
  );
  if (known != null) return;
  await db.create(
    data: Device(
      pubNubPublished: false,
      branchId: login.branchId,
      businessId: login.businessId,
      defaultApp: login.defaultApp,
      phone: login.phone,
      userId: login.userId,
      linkingCode: login.linkingCode,
      deviceName: Platform.operatingSystem,
      deviceVersion: await version(),
    ),
  );
}
