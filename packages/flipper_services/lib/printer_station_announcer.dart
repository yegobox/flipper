import 'dart:async';

import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/helperModels/talker.dart';

/// Says every minute that this computer can print for others, and on what.
class PrinterStationAnnouncer {
  PrinterStationAnnouncer({
    required this.announce,
    required this.printer,
    this.every = StationTracker.every,
  });

  final Future<void> Function(PrinterStation station) announce;

  /// The printer a receipt from another till would go to. Called on a timer,
  /// so it must not ask the OS.
  final ({String? name, bool hasProblem}) Function() printer;
  final Duration every;

  Timer? _timer;

  void start({required String branchId, required String deviceId}) {
    stop();
    var busy = false;
    Future<void> tell() async {
      if (busy) return;
      busy = true;
      try {
        final (:name, :hasProblem) = printer();
        await announce(
          PrinterStation(
            deviceId: deviceId,
            branchId: branchId,
            printer: name,
            hasProblem: hasProblem,
            at: DateTime.now().toUtc().toIso8601String(),
          ),
        );
      } catch (e) {
        talker.warning('[delegation] could not say this computer is here: $e');
      } finally {
        busy = false;
      }
    }

    _timer = Timer.periodic(every, (_) => unawaited(tell()));
    unawaited(tell());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
