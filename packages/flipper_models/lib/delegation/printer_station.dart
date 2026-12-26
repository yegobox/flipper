import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/branch_catalog_cloud_sync.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';

/// What a computer that prints for others says about itself.
class PrinterStation {
  const PrinterStation({
    required this.deviceId,
    required this.branchId,
    required this.at,
    this.printer,
    this.hasProblem = false,
    this.run,
  });

  factory PrinterStation.fromDoc(Map<String, dynamic> doc) => PrinterStation(
    deviceId: '${doc['_id']}',
    branchId: '${doc['branchId'] ?? ''}',
    printer: doc['printer'] as String?,
    hasProblem: doc['hasProblem'] == true,
    at: '${doc['at'] ?? ''}',
    run: doc['run'] as String?,
  );

  final String deviceId;
  final String branchId;

  /// The printer it would print on, or null when it does not know yet.
  final String? printer;

  /// It looked lately, and no printer could take a receipt.
  final bool hasProblem;

  /// Its own clock when it said so. Clocks differ between computers, so this
  /// mostly tells one message from the next (see [StationTracker]).
  final String at;

  /// Which run of the app said it. Two at the same time mean two computers
  /// share [deviceId].
  final String? run;

  Map<String, dynamic> toDoc() => {
    '_id': deviceId,
    'id': deviceId,
    'branchId': branchId,
    'printer': printer,
    'hasProblem': hasProblem,
    'at': at,
    'run': run,
  };
}

enum StationHealth {
  /// Heard from, and it has a printer.
  ready,

  /// Heard from, but no printer can take a receipt.
  printerProblem,

  /// Heard from, but it has not looked for a printer yet.
  unchecked,

  /// Known, and it may answer any moment.
  checking,

  /// Not heard from for a while.
  offline,

  /// It never said anything: an older version, or never opened on this branch.
  unknown,
}

/// Tells which computers are there by when their messages *arrive*, so a
/// computer with a wrong clock is not taken for offline.
class StationTracker {
  /// Computers say they are there this often.
  static const every = Duration(minutes: 1);
  static const _lostAfter = Duration(seconds: 150);
  static const _answersWithin = Duration(seconds: 75);

  final _stations = <String, PrinterStation>{};
  final _firstSeen = <String, DateTime>{};
  final _heard = <String, DateTime>{};

  void update(List<PrinterStation> stations, DateTime now) {
    for (final station in stations) {
      final id = station.deviceId;
      final known = _stations[id];
      _stations[id] = station;
      if (known == null) {
        _firstSeen[id] = now;
        // Stored earlier. Believe its time when that is recent; otherwise its
        // next message settles it.
        final at = DateTime.tryParse(station.at);
        if (at != null && now.difference(at).abs() < _lostAfter) {
          _heard[id] = now;
        }
      } else if (known.at != station.at) {
        _heard[id] = now;
      }
    }
  }

  String? printerOf(String deviceId) => _stations[deviceId]?.printer;

  StationHealth healthOf(String deviceId, DateTime now) {
    final station = _stations[deviceId];
    if (station == null) return StationHealth.unknown;
    final heard = _heard[deviceId];
    if (heard != null && now.difference(heard) < _lostAfter) {
      if (station.hasProblem) return StationHealth.printerProblem;
      return station.printer == null
          ? StationHealth.unchecked
          : StationHealth.ready;
    }
    return heard == null &&
            now.difference(_firstSeen[deviceId]!) < _answersWithin
        ? StationHealth.checking
        : StationHealth.offline;
  }
}

/// The `printer_stations` collection: one small document per computer.
class PrinterStationStore {
  const PrinterStationStore(this._ditto);

  final Ditto? Function() _ditto;
  static const _collection = 'printer_stations';

  /// Saves [station], and returns the [PrinterStation.run] that was there.
  /// Throws when nothing could be saved: null means nobody was there.
  Future<String?> announce(PrinterStation station) async {
    final ditto = _ditto();
    if (ditto == null) throw StateError('Ditto is not open');
    await _subscribe(ditto, station.branchId);
    final before = await ditto.store.execute(
      'SELECT * FROM $_collection WHERE _id = :id',
      arguments: {'id': station.deviceId},
    );
    await ditto.store.execute(
      'INSERT INTO $_collection DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {'doc': station.toDoc()},
    );
    return before.items.firstOrNull?.value['run'] as String?;
  }

  Stream<List<PrinterStation>> watch(String branchId) {
    dynamic observer;
    var cancelled = false;
    late final StreamController<List<PrinterStation>> controller;
    controller = StreamController<List<PrinterStation>>(
      onListen: () async {
        try {
          final ditto = _ditto();
          if (ditto == null) throw StateError('Ditto is not open');
          await _subscribe(ditto, branchId);
          if (cancelled) return;
          observer = registerTrackedObserver(
            ditto: ditto,
            name: 'printer_stations',
            collection: _collection,
            query: 'SELECT * FROM $_collection WHERE branchId = :branchId',
            arguments: {'branchId': branchId},
            onChange: (QueryResult result) {
              if (controller.isClosed) return;
              controller.add([
                for (final item in result.items)
                  PrinterStation.fromDoc(Map<String, dynamic>.from(item.value)),
              ]);
            },
          );
        } catch (e, s) {
          talker.error('[delegation] could not watch computers: $e', s);
          if (!controller.isClosed) controller.addError(e, s);
        }
      },
      onCancel: () {
        cancelled = true;
        return cancelDittoStoreObserver(observer);
      },
    );
    return controller.stream;
  }

  Future<void> _subscribe(Ditto ditto, String branchId) =>
      ensureBranchDelegationCloudSubscription(
        ditto: ditto,
        branchId: branchId,
        collection: _collection,
      );
}
