import 'package:flutter/foundation.dart';
import 'package:supabase_models/brick/models/device.model.dart';

/// Device-name saves, shared by every open print delegation panel.
///
/// Settings can be closed and reopened while a save is still running, so two
/// panels may save the same device's name. Saves for one device run one after
/// another, in the order they were asked for, so an older name never lands
/// over a newer one. A panel that opens meanwhile waits for them before it
/// reads the name, and [saved] tells every open panel the name that landed.
class DeviceNameSaves {
  DeviceNameSaves._();

  static final _queues = <String, Future<void>>{};

  /// The last name saved, and the device it belongs to.
  static final saved = ValueNotifier<({String deviceId, String name})?>(null);

  /// Runs [save] after every earlier save for [deviceId], then announces
  /// [name] through [saved]. Errors reach the caller and never block the next
  /// save.
  static Future<void> run(
    String deviceId,
    String name,
    Future<void> Function() save,
  ) {
    final before = _queues[deviceId] ?? Future<void>.value();
    final mine = before.then((_) async {
      await save();
      saved.value = (deviceId: deviceId, name: name);
    });
    final tail = mine.catchError((Object _) {});
    _queues[deviceId] = tail;
    tail.whenComplete(() {
      if (identical(_queues[deviceId], tail)) _queues.remove(deviceId);
    });
    return mine;
  }

  /// Writes [friendlyName] onto this device's registration row, keeping every
  /// other field as the row stands right before the write.
  ///
  /// Brick only writes whole rows, and desktop post-login setup can re-register
  /// the same device id (new branch, business or user) at any time. So the row
  /// is read again just before writing: if registration changed it, the label
  /// goes onto the newer row instead, and if the device left this branch
  /// nothing is written.
  static Future<void> rename({
    required String? friendlyName,
    required Future<Device?> Function() lookup,
    required Future<void> Function(Device updated) write,
  }) async {
    var row = await lookup();
    for (var check = 0; check < 3; check++) {
      if (row == null) {
        throw StateError('This device is not registered on this branch');
      }
      final latest = await lookup();
      if (latest != null && _sameRegistration(row, latest)) {
        return write(_withLabel(latest, friendlyName));
      }
      row = latest;
    }
    throw StateError('This device is being registered; try again');
  }

  static bool _sameRegistration(Device a, Device b) =>
      a.id == b.id &&
      a.branchId == b.branchId &&
      a.businessId == b.businessId &&
      a.userId == b.userId &&
      a.linkingCode == b.linkingCode &&
      a.deviceName == b.deviceName &&
      a.deviceVersion == b.deviceVersion &&
      a.phone == b.phone &&
      a.defaultApp == b.defaultApp &&
      a.pubNubPublished == b.pubNubPublished &&
      a.deletedAt == b.deletedAt;

  static Device _withLabel(Device row, String? friendlyName) => Device(
    id: row.id,
    linkingCode: row.linkingCode,
    deviceName: row.deviceName,
    friendlyName: friendlyName,
    deviceVersion: row.deviceVersion,
    pubNubPublished: row.pubNubPublished,
    phone: row.phone,
    branchId: row.branchId,
    businessId: row.businessId,
    userId: row.userId,
    defaultApp: row.defaultApp,
    deletedAt: row.deletedAt,
  );

  /// Completes once no save for [deviceId] is running.
  static Future<void> settled(String deviceId) =>
      _queues[deviceId] ?? Future<void>.value();

  @visibleForTesting
  static void debugReset() {
    _queues.clear();
    saved.value = null;
  }
}
