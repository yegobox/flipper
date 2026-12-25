import 'dart:async';
import 'dart:collection';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/request_outcome.dart';

/// Signs and prints one receipt. Kept apart from [DelegationReceiver], which
/// only decides what may be done and when.
abstract class DelegatedReceiptWork {
  /// Has RRA sign the receipt and saves it. [onSigned] runs the moment RRA
  /// answers, before anything is saved.
  Future<Receipt?> sign(
    DelegationJob job, {
    required Future<void> Function(RwApiResponse reply) onSigned,
  });

  /// Saves a receipt RRA signed before a restart. Never calls RRA.
  Future<Receipt?> saveSigned(DelegationJob job, RwApiResponse reply);

  /// Prints a signed receipt with nobody at the computer. Never calls RRA and
  /// never opens a dialog. Throws when no paper came out.
  Future<void> print(
    DelegationJob job,
    RwApiResponse reply, {
    Receipt? receipt,
  });
}

/// Fulfils the receipts other tills send to this computer.
///
/// One at a time, in the order they were sent: two receipts signed together
/// can take the same invoice number. Every step is saved before the next one
/// starts, so after a restart it carries on, and a receipt RRA may already
/// have signed is never sent again.
class DelegationReceiver {
  DelegationReceiver({
    required this.store,
    required this.work,
    required this.canServeBranch,
    this.onReceived,
    this.onFinished,
    this.retryDelays = const [
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 5),
    ],
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DelegationJobStore store;
  final DelegatedReceiptWork work;

  /// Whether this computer is on [branchId] now. Invoice numbers and EBM
  /// details come from the open branch, so other branches' jobs wait.
  final bool Function(String? branchId) canServeBranch;

  /// A new job arrived (once per job).
  final void Function(DelegationJob job)? onReceived;

  /// A job ended with [DelegationStep.status].
  final Future<void> Function(DelegationJob job, DelegationStep step)?
  onFinished;

  /// Waits before trying again when RRA was not reached or paper did not come
  /// out. After the last one the job stays as it is until someone retries it.
  final List<Duration> retryDelays;
  final DateTime Function() _now;

  /// A receipt nobody waits for any more is not printed by surprise.
  static const _printStaleAfter = Duration(hours: 24);

  StreamSubscription<List<DelegationJob>>? _jobs;
  final _queue = Queue<DelegationJob>();
  final _queued = <String>{};
  final _announced = <String>{};
  final _attempts = <String, int>{};
  final _waiting = <String, Timer>{};

  /// Jobs whose print was given up on in this session.
  final _gaveUp = <String>{};

  /// Jobs whose wait is over, so a failed one may start again.
  final _due = <String>{};
  Future<void>? _running;

  /// Completes when there is nothing left to do right now.
  Future<void> get idle => _running ?? Future.value();

  /// Follows the jobs sent to [deviceId]. A job already being worked on
  /// finishes first, also when the branch or user changes.
  Future<void> listen({
    required String branchId,
    required String deviceId,
  }) async {
    await stop();
    _jobs = store
        .watch(branchId: branchId, deviceId: deviceId)
        .listen(
          enqueue,
          onError: (Object e, StackTrace s) =>
              talker.error('[delegation] job stream failed: $e', s),
        );
  }

  /// Stops taking jobs. What is not started yet is picked up again by the
  /// next [listen].
  Future<void> stop() async {
    final jobs = _jobs;
    _jobs = null;
    for (final job in _queue) {
      _queued.remove(job.key);
    }
    _queue.clear();
    for (final timer in _waiting.values) {
      timer.cancel();
    }
    _waiting.clear();
    _attempts.clear();
    _gaveUp.clear();
    _due.clear();
    try {
      await jobs?.cancel();
    } catch (e) {
      // The Ditto it was opened on is already closed (logout).
      talker.warning('[delegation] ignoring stale subscription: $e');
    }
  }

  /// Adds [jobs] that are not already queued, oldest first.
  void enqueue(List<DelegationJob> jobs) {
    final fresh = [
      for (final job in jobs)
        if (_isNew(job)) job,
    ]..sort((a, b) => a.sentAt.compareTo(b.sentAt));
    for (final job in fresh) {
      _queued.add(job.key);
      _queue.add(job);
    }
    if (_queue.isNotEmpty) _running ??= _drain();
  }

  bool _isNew(DelegationJob job) {
    if (_queued.contains(job.key)) return false;
    // New, or sent back by "Retry" on the Print Delegation screen.
    if (job.status == 'delegated') return true;
    return !_waiting.containsKey(job.key) && !_gaveUp.contains(job.key);
  }

  Future<void> _drain() async {
    // Let every job of this batch in before the first one starts.
    await null;
    while (_queue.isNotEmpty) {
      final job = _queue.removeFirst();
      try {
        await _handle(job);
      } catch (e, s) {
        // Usually the step could not be saved. Nothing after an unsaved step
        // has run, so trying again later is safe.
        talker.error('[delegation] ${job.key} stopped: $e', s);
        _later(job);
      } finally {
        _queued.remove(job.key);
      }
    }
    _running = null;
  }

  Future<void> _handle(DelegationJob queued) async {
    // It may have changed, or been replaced, while it waited.
    final job = await store.read(queued.id);
    if (job == null || job.key != queued.key) return;
    if (!canServeBranch(job.branchId)) return;
    if (job.status == 'delegated' && !_due.contains(job.key)) {
      // Someone asked for it, so an earlier wait or giving up is over.
      _waiting.remove(job.key)?.cancel();
      _attempts.remove(job.key);
      _gaveUp.remove(job.key);
    }
    // The stream can still deliver a step this job has already moved past.
    // An ended job only starts again when it is due, or someone retried it.
    final due = _due.remove(job.key);
    if (job.status == 'failed' && !due) return;
    if (job.status == 'completed' && job.step == DelegationStep.printed) return;

    switch (job.step) {
      case null when job.status == 'processing':
        // An older version stopped halfway, before or after RRA signed it.
        return _finish(job, DelegationStep.signUnknown, error: unknownMessage);
      case null:
      case DelegationStep.sent:
      case DelegationStep.received:
      case DelegationStep.signFailed:
        if (_announced.add(job.key)) _announce(job);
        await store.saveStep(
          job,
          DelegationStep.received,
          fields: {'errorMessage': null},
        );
        return _sign(job);
      case DelegationStep.signing:
      case DelegationStep.signUnknown:
        // This computer stopped while RRA was answering.
        return _finish(job, DelegationStep.signUnknown, error: unknownMessage);
      case DelegationStep.signed:
        final reply = job.signedReply!;
        return _print(job, reply, await _saveSigned(job, reply));
      case DelegationStep.saved:
      case DelegationStep.printing:
      case DelegationStep.printFailed:
        final signedAt = job.signedAt;
        final stale =
            job.status != 'delegated' &&
            signedAt != null &&
            _now().difference(signedAt) > _printStaleAfter;
        if (stale) {
          _gaveUp.add(job.key);
          if (job.step == DelegationStep.printFailed) return;
          return _finish(
            job,
            DelegationStep.printFailed,
            error: 'Signed, but not printed.',
          );
        }
        return _print(job, job.signedReply!, null);
      case DelegationStep.printed:
        return _finish(job, DelegationStep.printed);
    }
  }

  void _announce(DelegationJob job) {
    try {
      onReceived?.call(job);
    } catch (e, s) {
      talker.error('[delegation] ${job.key} not announced: $e', s);
    }
  }

  /// Kept with a job nobody can tell the outcome of.
  static const unknownMessage =
      'The connection to RRA was lost while signing. Check whether RRA has '
      'this receipt before trying again.';

  Future<void> _sign(DelegationJob job) async {
    await store.saveStep(job, DelegationStep.signing);
    RwApiResponse? reply;
    Receipt? receipt;
    try {
      receipt = await work.sign(
        job,
        onSigned: (signed) async {
          reply = signed;
          try {
            await store.saveStep(
              job,
              DelegationStep.signed,
              fields: DelegationJob.signedFields(signed, at: _now()),
            );
          } catch (e, s) {
            // RRA has signed: carry on, the next step saves it again.
            talker.error('[delegation] ${job.key} signed, not noted: $e', s);
          }
        },
      );
    } on ReceiptSignedNotPrintedException catch (e) {
      talker.warning('[delegation] ${job.key}: $e');
      reply = e.response;
      receipt = e.receipt;
    } catch (e, s) {
      if (reply == null) {
        talker.error('[delegation] ${job.key} not signed: $e', s);
        return _notSigned(job, e);
      }
      // Signed, then something could not be saved. It still has to print.
      talker.error('[delegation] ${job.key} signed, not saved: $e', s);
    }
    final signed = reply;
    if (signed == null) {
      return _finish(job, DelegationStep.signUnknown, error: unknownMessage);
    }
    await store.saveStep(
      job,
      DelegationStep.saved,
      fields: {
        ...DelegationJob.signedFields(signed, at: _now()),
        'receiptRowId': receipt?.transactionId,
      },
    );
    await _print(job, signed, receipt);
  }

  Future<void> _notSigned(DelegationJob job, Object error) async {
    if (error is RequestNotSentException) {
      await _finish(
        job,
        DelegationStep.signFailed,
        error: _message(error),
        retry: true,
      );
      return;
    }
    // RRA's refusals are plain Exceptions. Anything else, such as a broken
    // reply, could have come after RRA signed.
    final refused =
        error is Exception &&
        error is! RequestOutcomeUnknownException &&
        error is! FormatException;
    await _finish(
      job,
      refused ? DelegationStep.signFailed : DelegationStep.signUnknown,
      error: refused ? _message(error) : unknownMessage,
    );
  }

  Future<Receipt?> _saveSigned(DelegationJob job, RwApiResponse reply) async {
    try {
      final receipt = await work.saveSigned(job, reply);
      await store.saveStep(
        job,
        DelegationStep.saved,
        fields: {'receiptRowId': receipt?.transactionId},
      );
      return receipt;
    } catch (e, s) {
      talker.error('[delegation] ${job.key} signed, not saved: $e', s);
      return null;
    }
  }

  Future<void> _print(
    DelegationJob job,
    RwApiResponse reply,
    Receipt? receipt,
  ) async {
    await store.saveStep(job, DelegationStep.printing);
    try {
      await work.print(job, reply, receipt: receipt);
    } catch (e, s) {
      talker.error('[delegation] ${job.key} not printed: $e', s);
      return _finish(
        job,
        DelegationStep.printFailed,
        error: 'Signed, but not printed: ${_message(e)}',
        retry: true,
      );
    }
    await _finish(job, DelegationStep.printed);
  }

  Future<void> _finish(
    DelegationJob job,
    DelegationStep step, {
    String? error,
    bool retry = false,
  }) async {
    // Before the write: the observer can answer it at once.
    if (retry) {
      _later(job);
    } else if (step == DelegationStep.printFailed) {
      _gaveUp.add(job.key);
    }
    await store.saveStep(job, step, fields: {'errorMessage': error});
    try {
      await onFinished?.call(job, step);
    } catch (e, s) {
      talker.error('[delegation] ${job.key} follow-up failed: $e', s);
    }
  }

  void _later(DelegationJob job) {
    final tried = _attempts[job.key] ?? 0;
    if (tried >= retryDelays.length) {
      _gaveUp.add(job.key);
      return;
    }
    _attempts[job.key] = tried + 1;
    _waiting[job.key]?.cancel();
    _waiting[job.key] = Timer(retryDelays[tried], () {
      _waiting.remove(job.key);
      _due.add(job.key);
      enqueue([job]);
    });
  }

  static String _message(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }
}
