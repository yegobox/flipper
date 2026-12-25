import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/branch_catalog_cloud_sync.dart';
import 'package:flipper_models/sync/ditto_observer_registry.dart';
import 'package:flipper_models/sync/ditto_observer_utils.dart';
import 'package:flipper_services/data_connector_session_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:supabase_models/brick/repository/storage.dart';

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

/// Tells apart the devices that send receipts. Phones have no device id, and
/// every iPhone has the same [deviceName].
String delegationSenderId(String deviceName) {
  if (!getIt.isRegistered<LocalStorage>()) return deviceName;
  final box = getIt<LocalStorage>();
  for (final id in [
    box.getThisDeviceId(),
    box.readString(key: DataConnectorSessionService.installIdKey),
  ]) {
    if (id != null && id.isNotEmpty) return id;
  }
  return deviceName;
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
  }) => _watchAll(
    'delegation_jobs',
    branchId: branchId,
    where:
        'selectedDelegationDeviceId = :deviceId '
        "AND (status = 'delegated' OR status = 'processing' "
        "OR status = '${DelegationJob.printQueued}' "
        "OR status = 'print_working' OR step = 'printFailed' "
        'OR unsaved = true OR keepsTrying = true)',
    arguments: {'deviceId': deviceId},
  );

  /// What [sentFrom] sent away since [since], also when it is done.
  Stream<List<DelegationJob>> watchSent({
    required String branchId,
    required String sentFrom,
    required DateTime since,
  }) => _watchAll(
    'delegation_sent',
    branchId: branchId,
    where:
        'sentFrom = :sentFrom AND delegatedAt > :since '
        "AND receiptType != 'TEST'",
    arguments: {'sentFrom': sentFrom, 'since': since.toIso8601String()},
  );

  /// What a person on this computer may have to sort out: what went wrong with
  /// receipts sent to or from it, and those it sent that wait to be picked up.
  Stream<List<DelegationJob>> watchTrouble({
    required String branchId,
    required String deviceId,
    required String sentFrom,
    required DateTime since,
  }) => _watchAll(
    'delegation_trouble',
    branchId: branchId,
    where:
        "delegatedAt > :since AND receiptType != 'TEST' AND ("
        '((selectedDelegationDeviceId = :deviceId OR sentFrom = :sentFrom) '
        "AND (status = 'failed' OR step = 'printFailed')) "
        "OR (sentFrom = :sentFrom AND (status = 'delegated' "
        "OR status = '${DelegationJob.printQueued}')))",
    arguments: {
      'deviceId': deviceId,
      'sentFrom': sentFrom,
      'since': since.toIso8601String(),
    },
  );

  Stream<List<DelegationJob>> _watchAll(
    String name, {
    required String branchId,
    required String where,
    required Map<String, dynamic> arguments,
  }) {
    dynamic observer;
    var cancelled = false;
    late final StreamController<List<DelegationJob>> controller;
    controller = StreamController<List<DelegationJob>>(
      onListen: () async {
        try {
          final ditto = _open;
          await ensureBranchDelegationCloudSubscription(
            ditto: ditto,
            branchId: branchId,
          );
          if (cancelled) return;
          observer = registerTrackedObserver(
            ditto: ditto,
            name: name,
            collection: _collection,
            query:
                'SELECT * FROM $_collection '
                'WHERE branchId = :branchId AND $where',
            arguments: {'branchId': branchId, ...arguments},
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
      onCancel: () {
        cancelled = true;
        return cancelDittoStoreObserver(observer);
      },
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
          'job': {
            ...job.doc,
            'delegatedFromDevice': ditto.deviceName,
            'sentFrom': delegationSenderId(ditto.deviceName),
          },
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

  /// Someone checked RRA for the receipt of [job], whose signing was cut off.
  /// With [hasIt] the job is over; without, it is signed. Only for the very
  /// try they looked at. Returns whether it was still waiting for that.
  Future<bool> answerUnknown(DelegationJob job, {required bool hasIt}) async {
    if (!job.mayBeSigned) return false;
    final step = hasIt ? DelegationStep.confirmed : DelegationStep.received;
    return _updateIfUnchanged(job, {
      'step': step.name,
      'stepFor': job.sentAt,
      // "delegated" wakes the receiving computer.
      'status': hasIt ? step.status : 'delegated',
      'errorMessage': null,
      // Also after a copy or refund reused the document.
      if (hasIt && DelegationJob.signedOnce(job.receiptType))
        DelegationJob.confirmedKey(job.receiptType): {
          'subTotal': job.doc['subTotal'],
        },
    });
  }

  /// Asks the receiving computer to try [id] again: to print it when it was
  /// signed, else to sign it. Never one that RRA may already have. Returns
  /// whether it was asked.
  Future<bool> retry(String id) async {
    final job = await read(id);
    if (job == null || job.isAskedFor) return false;
    if (job.mayBeSigned) return false;
    if (job.status != 'failed' && job.step != DelegationStep.printFailed) {
      return false;
    }
    return _updateIfUnchanged(job, {
      // "delegated" would have a print-only one signed.
      'status': job.isPrintOnly ? DelegationJob.printQueued : 'delegated',
      'askedAgainFor': job.sentAt,
    });
  }

  /// Hands [job], as it was when the person chose to, to another computer; the
  /// first one drops it once it hears.
  /// Returns whether it was handed over.
  Future<bool> sendTo(DelegationJob job, String deviceId) async {
    if (!job.canGoElsewhere) return false;
    final sentAt = DateTime.now().toIso8601String();
    return _updateIfUnchanged(job, {
      'delegatedAt': sentAt,
      'selectedDelegationDeviceId': deviceId,
      'status': job.statusFor(DelegationStep.sent),
      'step': DelegationStep.sent.name,
      'stepFor': sentAt,
      'errorMessage': null,
      'keepsTrying': null,
      'processingDevice': null,
    });
  }

  /// Writes [fields] unless the job was replaced, or moved on, since it was
  /// read. Every write changes `updatedAt`.
  Future<bool> _updateIfUnchanged(
    DelegationJob job,
    Map<String, dynamic> fields,
  ) async {
    final seen = job.doc['updatedAt'];
    final values = {...fields, 'updatedAt': DateTime.now().toIso8601String()};
    final result = await _open.store.execute(
      'UPDATE $_collection SET '
      '${values.keys.map((k) => '$k = :$k').join(', ')} '
      'WHERE _id = :id AND delegatedAt = :sentAt'
      '${seen == null ? '' : ' AND updatedAt = :seen'}',
      arguments: {
        ...values,
        'id': job.id,
        'sentAt': job.sentAt,
        if (seen != null) 'seen': seen,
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
