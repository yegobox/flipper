import 'dart:async';
import 'dart:math';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';

/// Signs and prints one receipt. Kept apart from [DelegationReceiver], which
/// only decides what may be done and when.
abstract class DelegatedReceiptWork {
  /// Has RRA sign the receipt and saves it, telling [watch] on the way.
  Future<Receipt?> sign(DelegationJob job, {required RraSigningWatch watch});

  /// Saves a receipt RRA signed before a restart. Never calls RRA.
  Future<Receipt?> saveSigned(DelegationJob job, RwApiResponse reply);

  /// Prints a signed receipt with nobody at the computer. Never calls RRA and
  /// never opens a dialog. Throws when no paper came out.
  /// Without a [reply] it is the plain receipt of a shop not on EBM.
  Future<void> print(
    DelegationJob job,
    RwApiResponse? reply, {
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

  /// A job ended with [DelegationStep.status], or waits to be tried again.
  /// Its document says why.
  final Future<void> Function(DelegationJob job, DelegationStep step)?
  onFinished;

  /// Waits before trying again. A receipt RRA was not reached for, or that is
  /// signed but not saved, keeps the last one for as long as it takes; a print
  /// that failed is left after it, until someone retries it or this computer
  /// starts again.
  final List<Duration> retryDelays;
  final DateTime Function() _now;

  /// A receipt nobody waits for any more is not printed by surprise.
  static const _printStaleAfter = Duration(hours: 24);

  /// How soon to look again at a job of a branch this computer is not on.
  static const _branchCheck = Duration(seconds: 30);

  StreamSubscription<List<DelegationJob>>? _jobs;
  final _queue = <DelegationJob>[];
  final _queued = <String>{};
  final _attempts = <String, int>{};
  final _waiting = <String, Timer>{};

  /// Receipts RRA signed whose reply is not saved yet, by job id. Until it is,
  /// nothing else of that sale may be signed here.
  final _held = <String, ({DelegationJob job, Map<String, dynamic> fields})>{};

  /// Jobs that came out of the printer, in case saving that fails.
  final _onPaper = <String>{};

  /// Counts [listen] and [stop], so only the latest one takes effect.
  int _turn = 0;

  /// Jobs whose print was given up on in this session.
  final _gaveUp = <String>{};

  /// Jobs whose wait is over, so a failed one may start again.
  final _due = <String>{};
  Future<void>? _running;

  /// No receipt is under way, and no reply from RRA still has to be saved.
  /// Only then may this computer take another id: the jobs stay with the old
  /// one.
  bool get canLeave => _running == null && _held.isEmpty;

  /// Completes when there is nothing left to do right now.
  Future<void> get idle => _running ?? Future.value();

  /// Follows the jobs sent to [deviceId]. A job already being worked on
  /// finishes first, also when the branch or user changes.
  Future<void> listen({
    required String branchId,
    required String deviceId,
  }) async {
    final stopping = stop();
    final turn = _turn;
    await stopping;
    // Stopped, or listening elsewhere, meanwhile.
    if (turn != _turn) return;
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
    _turn++;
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

  /// Adds [jobs] that are not already queued. The oldest one waiting is
  /// always next.
  void enqueue(List<DelegationJob> jobs) {
    for (final job in jobs) {
      if (!_isNew(job)) continue;
      _queued.add(job.key);
      _queue.add(job);
    }
    _queue.sort((a, b) {
      final byTime = a.sentAt.compareTo(b.sentAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    if (_queue.isNotEmpty) _running ??= _drain();
  }

  bool _isNew(DelegationJob job) {
    if (_queued.contains(job.key)) return false;
    // New, or sent back by "Retry" on the Print Delegation screen.
    if (job.isAskedFor) return true;
    // Its wait is over; one given up on may still have a receipt to save.
    if (_due.contains(job.key)) return true;
    return !_waiting.containsKey(job.key) && !_gaveUp.contains(job.key);
  }

  Future<void> _drain() async {
    // Let every job of this batch in before the first one starts.
    await null;
    while (_queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      try {
        await _handle(job);
      } catch (e, s) {
        // Usually the step could not be saved. Nothing after an unsaved step
        // has run, so trying again later is safe.
        talker.error('[delegation] ${job.key} stopped: $e', s);
        // A reply from RRA must not be given up on.
        _later(job, forever: _held.containsKey(job.id));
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
    final held = _held[job.id];
    if (held != null) {
      if (held.job.key == job.key) {
        await store.saveStep(job, DelegationStep.signed, fields: held.fields);
      } else {
        await store.keepSigned(held.job, held.fields);
      }
      _held.remove(job.id);
      return _handle(queued);
    }
    // Someone may be back on this branch before the next [listen].
    if (!canServeBranch(job.branchId)) return _wait(job, _branchCheck);
    if (job.isAskedFor && !_due.contains(job.key)) {
      // Someone asked for it, so an earlier wait or giving up is over.
      _waiting.remove(job.key)?.cancel();
      _attempts.remove(job.key);
      _gaveUp.remove(job.key);
      _onPaper.remove(job.key);
    }
    // The stream can still deliver a step this job has already moved past.
    // An ended job only starts again when it is due, or someone retried it.
    final due = _due.remove(job.key);
    if (job.isPrintOnly) return _printOnly(job, due: due);
    if (job.status == 'failed' && !due && !job.keepsTrying) return;
    if (job.isUnsaved && job.step != DelegationStep.signed) {
      await _saveSigned(job, job.signedReply!, at: job.step!);
    }
    if (job.status == 'completed' && job.step == DelegationStep.printed) return;

    switch (job.step) {
      case null when job.status == 'processing':
        // An older version stopped halfway, before or after RRA signed it.
        return _finish(job, DelegationStep.signUnknown, error: unknownMessage);
      case null:
      case DelegationStep.sent:
      case DelegationStep.received:
      case DelegationStep.signFailed:
        await store.saveStep(
          job,
          DelegationStep.received,
          fields: {'errorMessage': null, 'keepsTrying': null},
        );
        final earlier = DelegationJob.signedOnce(job.receiptType)
            ? job.signedEarlier()
            : null;
        if (earlier == null) return _sign(job);
        // Sent again after RRA had signed it.
        await store.saveStep(
          job,
          DelegationStep.signed,
          fields: earlier..remove('subTotal'),
        );
        return _handle(job);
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
        // Back here only to save the receipt.
        if (_gaveUp.contains(job.key)) return;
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
      case DelegationStep.confirmed:
        return;
    }
  }

  /// The sender finished this receipt. RRA is not involved here, so whatever
  /// was interrupted is simply printed. One that failed earlier is not: it may
  /// have come out late, or been dealt with another way.
  Future<void> _printOnly(DelegationJob job, {required bool due}) async {
    if (job.status == job.statusFor(DelegationStep.printed)) return;
    if (job.step == DelegationStep.printFailed && !job.isAskedFor && !due) {
      return;
    }
    final sentAt = DateTime.tryParse(job.sentAt);
    if (!job.isRetry &&
        sentAt != null &&
        _now().difference(sentAt) > _printStaleAfter) {
      _gaveUp.add(job.key);
      if (job.step == DelegationStep.printFailed) return;
      return _finish(
        job,
        DelegationStep.printFailed,
        error: 'Not printed in time.',
      );
    }
    await store.saveStep(
      job,
      DelegationStep.received,
      fields: {'errorMessage': null},
    );
    await _print(job, job.signedReply, null);
  }

  /// Kept with a job nobody can tell the outcome of.
  static const unknownMessage =
      'The connection to RRA was lost while signing. Check whether RRA has '
      'this receipt before trying again.';

  Future<void> _sign(DelegationJob job) async {
    RwApiResponse? reply;
    Receipt? receipt;
    var sent = false;
    var replaced = false;
    var saved = true;
    // [work] runs on the job's branch; this asks about the open one.
    final outside = Zone.current;
    try {
      receipt = await work.sign(
        job,
        watch: RraSigningWatch(
          beforeSend: () async {
            if (!outside.run(() => canServeBranch(job.branchId))) {
              throw const _BranchLeftException();
            }
            await store.saveStep(job, DelegationStep.signing);
            sent = true;
          },
          onSigned: (signed) async {
            reply = signed;
            // Waiting for RRA used up its own tries, not the printer's.
            _attempts.remove(job.key);
            final fields = job.signedFields(signed, at: _now());
            _held[job.id] = (job: job, fields: fields);
            try {
              await store.saveStep(job, DelegationStep.signed, fields: fields);
              _held.remove(job.id);
            } on DelegationReplacedException {
              replaced = true;
              await _keepSigned(job, fields);
            } catch (e, s) {
              // RRA has signed: carry on, the next step saves it again.
              talker.error('[delegation] ${job.key} signed, not noted: $e', s);
            }
          },
        ),
      );
    } on ReceiptSignedNotPrintedException catch (e) {
      talker.warning('[delegation] ${job.key}: $e');
      reply ??= e.response;
      receipt = e.receipt;
      saved = false;
    } catch (e, s) {
      if (reply == null) {
        talker.error('[delegation] ${job.key} not signed: $e', s);
        return _notSigned(job, e, sent: sent);
      }
      // Signed, then something could not be saved. It still has to print.
      talker.error('[delegation] ${job.key} signed, not saved: $e', s);
      saved = false;
    }
    final signed = reply;
    if (signed == null) {
      return _notSigned(
        job,
        Exception('This computer did not get an answer from RRA.'),
        sent: sent,
      );
    }
    // Sent again while RRA was signing: the new job prints it.
    if (replaced) return;
    await store.saveStep(
      job,
      DelegationStep.saved,
      fields: {
        ...job.signedFields(signed, at: _now()),
        'receiptRowId': receipt?.transactionId,
        'unsaved': !saved,
      },
    );
    _held.remove(job.id);
    await _print(job, signed, receipt);
    if (!saved) _later(job, forever: true);
  }

  Future<void> _keepSigned(
    DelegationJob job,
    Map<String, dynamic> fields,
  ) async {
    try {
      await store.keepSigned(job, fields);
      _held.remove(job.id);
    } catch (e, s) {
      // Still held: the job that replaced it saves it before it signs.
      talker.error('[delegation] ${job.key} signed, not kept: $e', s);
    }
  }

  Future<void> _notSigned(
    DelegationJob job,
    Object error, {
    required bool sent,
  }) async {
    if (error is DelegationReplacedException) return;
    if (error is _BranchLeftException) return _wait(job, _branchCheck);
    if (error is RequestNotSentException) {
      return _finish(
        job,
        DelegationStep.signFailed,
        error: _message(error),
        fields: {'keepsTrying': true},
        retry: true,
      );
    }
    // Once the request is out, only a clear no from RRA means "not signed".
    final notSigned = !sent || error is RequestRefusedException;
    await _finish(
      job,
      notSigned ? DelegationStep.signFailed : DelegationStep.signUnknown,
      error: notSigned ? _message(error) : unknownMessage,
    );
  }

  /// Saves a receipt RRA has signed, leaving the job [at] its step.
  Future<Receipt?> _saveSigned(
    DelegationJob job,
    RwApiResponse reply, {
    DelegationStep at = DelegationStep.saved,
  }) async {
    Receipt? receipt;
    var saved = false;
    try {
      receipt = await work.saveSigned(job, reply);
      saved = true;
    } catch (e, s) {
      talker.error('[delegation] ${job.key} signed, not saved: $e', s);
    }
    await store.saveStep(
      job,
      at,
      fields: {
        'unsaved': !saved,
        if (saved) 'receiptRowId': receipt?.transactionId,
      },
    );
    if (!saved) _later(job, forever: true);
    return receipt;
  }

  Future<void> _print(
    DelegationJob job,
    RwApiResponse? reply,
    Receipt? receipt,
  ) async {
    if (_onPaper.contains(job.key)) return _finish(job, DelegationStep.printed);
    await store.saveStep(job, DelegationStep.printing);
    try {
      await work.print(job, reply, receipt: receipt);
      _onPaper.add(job.key);
    } catch (e, s) {
      talker.error('[delegation] ${job.key} not printed: $e', s);
      return _finish(
        job,
        DelegationStep.printFailed,
        error: job.isPrintOnly
            ? _message(e)
            : 'Signed, but not printed: ${_message(e)}',
        // A printer that never answered may still print it.
        retry: e is! TimeoutException,
      );
    }
    await _finish(job, DelegationStep.printed);
  }

  Future<void> _finish(
    DelegationJob job,
    DelegationStep step, {
    String? error,
    Map<String, dynamic> fields = const {},
    bool retry = false,
  }) async {
    // Before the write: the observer can answer it at once.
    if (retry) {
      _later(job, forever: step == DelegationStep.signFailed);
    } else if (step == DelegationStep.printFailed) {
      _gaveUp.add(job.key);
    }
    final end = {...fields, 'errorMessage': error};
    await store.saveStep(job, step, fields: end);
    try {
      await onFinished?.call(DelegationJob({...job.doc, ...end}), step);
    } catch (e, s) {
      talker.error('[delegation] ${job.key} follow-up failed: $e', s);
    }
  }

  void _later(DelegationJob job, {bool forever = false}) {
    final tried = _attempts[job.key] ?? 0;
    if (retryDelays.isEmpty || (tried >= retryDelays.length && !forever)) {
      _gaveUp.add(job.key);
      return;
    }
    _attempts[job.key] = tried + 1;
    _wait(job, retryDelays[min(tried, retryDelays.length - 1)]);
  }

  void _wait(DelegationJob job, Duration delay) {
    // Stopped while this job was under way: the next [listen] finds it.
    if (_jobs == null) return;
    _waiting[job.key]?.cancel();
    _waiting[job.key] = Timer(delay, () {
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

/// Someone here switched branch before the request to RRA went out.
class _BranchLeftException implements Exception {
  const _BranchLeftException();
}
