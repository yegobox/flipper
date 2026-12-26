import 'dart:async';

import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final printerStationStoreProvider = Provider<PrinterStationStore>(
  (ref) => PrinterStationStore(() => DittoService.instance.dittoInstance),
);

/// How the computers of a branch are doing at one moment.
class StationsView {
  const StationsView(this._tracker, this._now);
  final StationTracker _tracker;
  final DateTime _now;

  StationHealth healthOf(String deviceId) => _tracker.healthOf(deviceId, _now);
  String? printerOf(String deviceId) => _tracker.printerOf(deviceId);
}

/// Follows the computers of a branch that print for others. Only while a
/// screen shows it.
final printerStationsProvider = StreamProvider.autoDispose
    .family<StationsView, String>((ref, branchId) {
      final tracker = StationTracker();
      final views = StreamController<StationsView>();
      void show() => views.add(StationsView(tracker, DateTime.now()));
      final messages = ref.watch(printerStationStoreProvider).watch(branchId);
      final sub = messages.listen((stations) {
        tracker.update(stations, DateTime.now());
        show();
        // The store has said why; nothing is known about any computer then.
      }, onError: (Object _) => show());
      // Silence is news too.
      final clock = Timer.periodic(const Duration(seconds: 15), (_) => show());
      ref.onDispose(() {
        clock.cancel();
        unawaited(sub.cancel());
        unawaited(views.close());
      });
      return views.stream;
    });
