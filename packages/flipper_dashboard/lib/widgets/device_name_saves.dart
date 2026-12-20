import 'package:flutter/foundation.dart';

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

  /// Completes once no save for [deviceId] is running.
  static Future<void> settled(String deviceId) =>
      _queues[deviceId] ?? Future<void>.value();

  @visibleForTesting
  static void debugReset() {
    _queues.clear();
    saved.value = null;
  }
}
