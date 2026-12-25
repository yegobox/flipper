import 'dart:async';

import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/helperModels/talker.dart';

/// Says every minute that this computer can print for others, and on what.
class PrinterStationAnnouncer {
  PrinterStationAnnouncer({
    required this.announce,
    required this.findPrinter,
    this.every = StationTracker.every,
  });

  final Future<void> Function(PrinterStation station) announce;

  /// The printer a receipt from another till would go to, or null.
  final Future<String?> Function() findPrinter;
  final Duration every;

  Timer? _timer;

  void start({required String branchId, required String deviceId}) {
    stop();
    late final Timer timer;
    var busy = false;
    Future<void> tell() async {
      // Asking Windows for its printers can be slow.
      if (busy) return;
      busy = true;
      try {
        final printer = await findPrinter();
        // Stopped, or started for another branch, meanwhile.
        if (!identical(_timer, timer)) return;
        await announce(
          PrinterStation(
            deviceId: deviceId,
            branchId: branchId,
            printer: printer,
            at: DateTime.now().toUtc().toIso8601String(),
          ),
        );
      } catch (e) {
        talker.warning('[delegation] could not say this computer is here: $e');
      } finally {
        busy = false;
      }
    }

    _timer = timer = Timer.periodic(every, (_) => unawaited(tell()));
    unawaited(tell());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
