import 'dart:async';

import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

/// Says every minute that this computer can print for others, and on what.
class PrinterStationAnnouncer {
  PrinterStationAnnouncer({
    required this.announce,
    required this.printer,
    this.onSharedId,
    this.every = StationTracker.every,
    @visibleForTesting String? run,
  }) : _run = run ?? const Uuid().v4();

  /// Returns the run that spoke for this computer before.
  final Future<String?> Function(PrinterStation station) announce;

  /// Another computer uses this one's id. Both would sign the receipts sent
  /// to it, so this one has to take another.
  final Future<void> Function()? onSharedId;

  /// The printer a receipt from another till would go to. Called on a timer,
  /// so it must not ask the OS.
  final ({String? name, bool hasProblem}) Function() printer;
  final Duration every;

  Timer? _timer;
  final String _run;
  bool _givingUp = false;

  /// Counts [start] and [stop], so an answer that comes later is ignored.
  int _turn = 0;

  void start({required String branchId, required String deviceId}) {
    stop();
    final turn = _turn;
    var busy = false;
    // What was there before the first time is only the last run of this app.
    var hasSpoken = false;
    Future<void> tell() async {
      if (busy) return;
      busy = true;
      try {
        final (:name, :hasProblem) = printer();
        final before = await announce(
          PrinterStation(
            deviceId: deviceId,
            branchId: branchId,
            printer: name,
            hasProblem: hasProblem,
            at: DateTime.now().toUtc().toIso8601String(),
            run: _run,
          ),
        );
        if (turn != _turn) return;
        // Both may notice. Only one may go, or nobody is left on the id the
        // tills chose.
        final hasToGo =
            hasSpoken && before != null && before.compareTo(_run) > 0;
        hasSpoken = true;
        if (hasToGo) {
          talker.warning('[device] another computer also uses $deviceId');
          // Not waited for: this computer goes on saying it is here.
          unawaited(_giveUpId());
        }
      } catch (e) {
        talker.warning('[delegation] could not say this computer is here: $e');
      } finally {
        busy = false;
      }
    }

    _timer = Timer.periodic(every, (_) => unawaited(tell()));
    unawaited(tell());
  }

  Future<void> _giveUpId() async {
    if (_givingUp) return;
    _givingUp = true;
    try {
      await onSharedId?.call();
    } catch (e, s) {
      talker.error('[device] still shares its id: $e', s);
    } finally {
      _givingUp = false;
    }
  }

  void stop() {
    _turn++;
    _timer?.cancel();
    _timer = null;
  }
}
