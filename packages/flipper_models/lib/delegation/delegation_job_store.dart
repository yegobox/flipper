import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/branch_catalog_cloud_sync.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';

/// Where the receiving computer reads its jobs and saves each step.
abstract class DelegationJobStore {
  /// The jobs sent to [deviceId] that still need something done, now and on
  /// every change.
  Stream<List<DelegationJob>> watch({
    required String branchId,
    required String deviceId,
  });

  Future<DelegationJob?> read(String id);

  /// Saves a new print-only [job] for the computer it names.
  Future<void> sendToPrint(DelegationJob job);

  /// Follows one job, for the till that sent it. Null once it is gone.
  Stream<DelegationJob?> watchJob(String id);

  /// Saves [step] on [job]. Throws [DelegationReplacedException] when a newer
  /// job replaced it meanwhile.
  Future<void> saveStep(
    DelegationJob job,
    DelegationStep step, {
    Map<String, dynamic> fields = const {},
  });

  /// Keeps what RRA signed for [job] after a newer job replaced it, so that
  /// one does not sign it again.
  Future<void> keepSigned(DelegationJob job, Map<String, dynamic> fields);

  /// Writes [fields] on the sale, and nothing else: the computer that took
  /// the payment owns the rest of the row.
  Future<void> recordOnSale({
    required String transactionId,
    required String branchId,
    required Map<String, dynamic> fields,
  });
}

class DittoDelegationJobStore implements DelegationJobStore {
  DittoDelegationJobStore(this._ditto);

  final Ditto? Function() _ditto;

  static const _collection = 'transaction_delegations';

  Ditto get _open {
    final ditto = _ditto();
    if (ditto == null) throw StateError('Ditto is not open');
    return ditto;
  }

  @override
  Stream<List<DelegationJob>> watch({
    required String branchId,
    required String deviceId,
  }) {
    dynamic observer;
    late final StreamController<List<DelegationJob>> controller;
    controller = StreamController<List<DelegationJob>>(
      onListen: () async {
        try {
          final ditto = _open;
          await ensureBranchDelegationCloudSubscription(
            ditto: ditto,
            branchId: branchId,
          );
          if (controller.isClosed) return;
          observer = registerTrackedObserver(
            ditto: ditto,
            name: 'delegation_jobs',
            collection: _collection,
            query:
                'SELECT * FROM $_collection WHERE branchId = :branchId '
                'AND selectedDelegationDeviceId = :deviceId '
                "AND (status = 'delegated' OR status = 'processing' "
                "OR status = 'print_queued' OR status = 'print_working' "
                "OR step = 'printFailed' OR unsaved = true "
                'OR keepsTrying = true)',
            arguments: {'branchId': branchId, 'deviceId': deviceId},
            onChange: (QueryResult result) {
              if (controller.isClosed) return;
              controller.add([
                for (final item in result.items)
                  DelegationJob(Map<String, dynamic>.from(item.value)),
              ]);
            },
          );
        } catch (e, s) {
          talker.error('[delegation] could not watch for jobs: $e', s);
          if (!controller.isClosed) controller.addError(e, s);
        }
      },
      onCancel: () => cancelDittoStoreObserver(observer),
    );
    return controller.stream;
  }

  @override
  Future<DelegationJob?> read(String id) async {
    final result = await _open.store.execute(
      'SELECT * FROM $_collection WHERE _id = :id',
      arguments: {'id': id},
    );
    if (result.items.isEmpty) return null;
    return DelegationJob(Map<String, dynamic>.from(result.items.first.value));
  }

  @override
  Future<void> sendToPrint(DelegationJob job) async {
    try {
      final ditto = _open;
      await ensureBranchDelegationCloudSubscription(
        ditto: ditto,
        branchId: job.branchId!,
      );
      await ditto.store.execute(
        'INSERT INTO $_collection DOCUMENTS (:job)',
        arguments: {
          'job': {...job.doc, 'delegatedFromDevice': ditto.deviceName},
        },
      );
    } catch (e, s) {
      talker.error('[delegation] ${job.key} not sent to print: $e', s);
      throw const DelegationNotSentException.notSentToPrint();
    }
  }

  @override
  Stream<DelegationJob?> watchJob(String id) {
    dynamic observer;
    late final StreamController<DelegationJob?> controller;
    controller = StreamController<DelegationJob?>(
      onListen: () {
        try {
          observer = registerTrackedObserver(
            ditto: _open,
            name: 'delegation_job',
            collection: _collection,
            query: 'SELECT * FROM $_collection WHERE _id = :id',
            arguments: {'id': id},
            onChange: (QueryResult result) {
              if (controller.isClosed) return;
              controller.add(
                result.items.isEmpty
                    ? null
                    : DelegationJob(
                        Map<String, dynamic>.from(result.items.first.value),
                      ),
              );
            },
          );
        } catch (e, s) {
          controller.addError(e, s);
        }
      },
      onCancel: () => cancelDittoStoreObserver(observer),
    );
    return controller.stream;
  }

  @override
  Future<void> saveStep(
    DelegationJob job,
    DelegationStep step, {
    Map<String, dynamic> fields = const {},
  }) async {
    final ditto = _open;
    final now = DateTime.now().toIso8601String();
    final values = <String, dynamic>{
      'status': job.statusFor(step),
      'step': step.name,
      'stepFor': job.sentAt,
      'updatedAt': now,
      'processingDevice': ditto.deviceName,
      if (step.status == 'completed') 'completedAt': now,
      ...fields,
    };
    final saved = await ditto.store.execute(
      'UPDATE $_collection SET '
      '${values.keys.map((k) => '$k = :$k').join(', ')} '
      'WHERE _id = :id AND delegatedAt = :sentAt',
      arguments: {...values, 'id': job.id, 'sentAt': job.sentAt},
    );
    if (saved.mutatedDocumentIDs().isEmpty) {
      throw const DelegationReplacedException();
    }
  }

  @override
  Future<void> keepSigned(
    DelegationJob job,
    Map<String, dynamic> fields,
  ) async {
    final kept = DelegationJob({...job.doc, ...fields}).signedEarlier();
    if (kept == null) return;
    await _open.store.execute(
      'UPDATE $_collection SET signed${job.receiptType} = :kept '
      'WHERE _id = :id',
      arguments: {'kept': kept, 'id': job.id},
    );
  }

  /// Asks for a print-only job once more. Never touches one that signs.
  Future<bool> printAgain(String id) async {
    final result = await _open.store.execute(
      'UPDATE $_collection SET status = :status, updatedAt = :now '
      'WHERE _id = :id AND kind = :kind',
      arguments: {
        'status': DelegationJob.printQueued,
        'now': DateTime.now().toIso8601String(),
        'id': id,
        'kind': DelegationJob.printKind,
      },
    );
    return result.mutatedDocumentIDs().isNotEmpty;
  }

  /// Someone checked RRA for a receipt whose signing was cut off. With
  /// [hasIt] the job is over; without, it is signed. Only while it still
  /// waits for that answer. Returns whether it did.
  Future<bool> answerUnknown(String id, {required bool hasIt}) async {
    final step = hasIt ? DelegationStep.confirmed : DelegationStep.received;
    final result = await _open.store.execute(
      'UPDATE $_collection SET step = :step, status = :status, '
      'errorMessage = :none, updatedAt = :now '
      "WHERE _id = :id AND step = 'signUnknown'",
      arguments: {
        'step': step.name,
        // "delegated" wakes the receiving computer.
        'status': hasIt ? step.status : 'delegated',
        'none': null,
        'now': DateTime.now().toIso8601String(),
        'id': id,
      },
    );
    return result.mutatedDocumentIDs().isNotEmpty;
  }

  @override
  Future<void> recordOnSale({
    required String transactionId,
    required String branchId,
    required Map<String, dynamic> fields,
  }) async {
    // The job can arrive before its sale. Inserting just these fields lets
    // Ditto merge them with the rest of the row when it syncs in.
    await _open.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
      arguments: {
        'doc': {
          '_id': transactionId,
          'id': transactionId,
          'branchId': branchId,
          ...fields,
        },
      },
    );
  }
}
