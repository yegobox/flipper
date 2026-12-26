import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/helpers/rra_signing_watch.dart';
import 'package:flipper_services/delegation_receiver.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/delegation_receiver_test.dart
//
// A till that cannot sign or print sends its receipts here. Two sent together
// used to be signed side by side (same invoice number), one left halfway stayed
// stuck for good, and a print that failed made "Retry" sign the sale again.

/// The jobs, as Ditto keeps them. [failStep] makes saving that step fail once.
class _Store implements DelegationJobStore {
  final docs = <String, Map<String, dynamic>>{};
  final steps = <String>[];
  final _changes = StreamController<List<DelegationJob>>.broadcast();
  DelegationStep? failStep;
  int watching = 0;

  /// How many times saving "saved" fails.
  int failSaved = 0;
  Object? cancelError;
  Object? keepError;

  /// What the observer answers with: everything that is not finished.
  List<DelegationJob> get open => [
    for (final d in docs.values)
      if (d['status'] == 'delegated' ||
          d['status'] == 'processing' ||
          d['status'] == 'print_queued' ||
          d['status'] == 'print_working' ||
          d['step'] == 'printFailed' ||
          d['unsaved'] == true ||
          d['keepsTrying'] == true)
        DelegationJob({...d}),
  ];

  void send(
    String id, {
    String at = '2026-12-25T08:00:00',
    String type = 'NS',
    String branch = 'b1',
    Map<String, dynamic> fields = const {},
  }) {
    // An upsert, as in Ditto: other fields stay.
    docs[id] = {
      ...?docs[id],
      '_id': id,
      'transactionId': id,
      'branchId': branch,
      'receiptType': type,
      'status': 'delegated',
      'delegatedAt': at,
      ...DelegationJob.freshStep(at),
      ...fields,
    };
  }

  void notify() => _changes.add(open);

  /// What the Print Delegation screen's Retry does.
  void retry(String id) {
    docs[id]!['status'] = 'delegated';
    notify();
  }

  @override
  Stream<List<DelegationJob>> watch({
    required String branchId,
    required String deviceId,
  }) {
    late StreamController<List<DelegationJob>> out;
    StreamSubscription<List<DelegationJob>>? sub;
    out = StreamController(
      onListen: () {
        watching++;
        out.add(open);
        sub = _changes.stream.listen(out.add, onError: out.addError);
      },
      onCancel: () async {
        watching--;
        await sub?.cancel();
        if (cancelError != null) throw cancelError!;
      },
    );
    return out.stream;
  }

  void breakStream() => _changes.addError(StateError('observer lost'));

  @override
  Future<DelegationJob?> read(String id) async =>
      docs[id] == null ? null : DelegationJob({...docs[id]!});

  @override
  Future<void> saveStep(
    DelegationJob job,
    DelegationStep step, {
    Map<String, dynamic> fields = const {},
  }) async {
    if (failStep == step) {
      failStep = null;
      throw StateError('store busy');
    }
    if (failSaved > 0 &&
        (step == DelegationStep.saved || step == DelegationStep.signed)) {
      failSaved--;
      throw StateError('store busy');
    }
    final doc = docs[job.id];
    if (doc == null || doc['delegatedAt'] != job.sentAt) {
      throw const DelegationReplacedException();
    }
    doc.addAll({
      'status': job.statusFor(step),
      'step': step.name,
      'stepFor': job.sentAt,
      ...fields,
    });
    steps.add('${job.id}:${step.name}');
    notify();
  }

  @override
  Future<void> keepSigned(
    DelegationJob job,
    Map<String, dynamic> fields,
  ) async {
    if (keepError != null) throw keepError!;
    docs[job.id]!['signed${job.receiptType}'] =
        fields['signed${job.receiptType}'];
  }

  @override
  Future<void> sendToPrint(DelegationJob job) async =>
      docs[job.id] = {...job.doc};

  @override
  Stream<DelegationJob?> watchJob(String id) => const Stream.empty();

  @override
  Future<void> recordOnSale({
    required String transactionId,
    required String branchId,
    required Map<String, dynamic> fields,
  }) async {}
}

/// RRA and the printer. Each signing takes the next invoice number.
class _Work implements DelegatedReceiptWork {
  final signed = <String>[];
  final printed = <String>[];
  final savedAgain = <String>[];
  int invoice = 0;
  int signing = 0;
  int mostAtOnce = 0;

  /// Thrown before anything is sent.
  Object? early;
  void Function()? onWayToRra;
  void Function()? whileSigning;

  /// Thrown after the request went out, once each.
  final signErrors = <Object>[];

  /// Thrown after RRA signed.
  Object? afterSigning;

  /// RRA answered, but the caller never heard.
  bool silent = false;
  final printErrors = <Object>[];
  Object? saveError;

  @override
  Future<Receipt?> sign(
    DelegationJob job, {
    required RraSigningWatch watch,
  }) async {
    signing++;
    mostAtOnce = signing > mostAtOnce ? signing : mostAtOnce;
    try {
      await Future<void>.delayed(Duration.zero);
      if (early != null) throw early!;
      onWayToRra?.call();
      await watch.beforeSend();
      if (signErrors.isNotEmpty) throw signErrors.removeAt(0);
      signed.add(job.id);
      final reply = _reply(++invoice);
      if (silent) return null;
      whileSigning?.call();
      await watch.onSigned(reply);
      if (afterSigning != null) throw afterSigning!;
      return null;
    } finally {
      signing--;
    }
  }

  @override
  Future<Receipt?> saveSigned(DelegationJob job, RwApiResponse reply) async {
    savedAgain.add('${job.id}#${reply.usedInvcNo}');
    if (saveError != null) throw saveError!;
    return null;
  }

  @override
  Future<void> print(
    DelegationJob job,
    RwApiResponse? reply, {
    Receipt? receipt,
  }) async {
    if (printErrors.isNotEmpty) throw printErrors.removeAt(0);
    printed.add('${job.id}#${reply?.usedInvcNo}');
  }
}

RwApiResponse _reply(int invoice) =>
    RwApiResponse(resultCd: '000', resultMsg: 'ok', usedInvcNo: invoice);

void main() {
  late _Store store;
  late _Work work;
  late List<String> finished;
  final now = DateTime.utc(2026, 12, 25, 9);

  DelegationReceiver receiver({
    List<Duration> delays = const [],
    Future<void> Function(DelegationJob, DelegationStep)? onFinished,
  }) {
    final r = DelegationReceiver(
      store: store,
      work: work,
      canServeBranch: (b) => b == 'b1',
      onFinished:
          onFinished ??
          (job, step) async => finished.add('${job.id}:${step.name}'),
      retryDelays: delays,
      now: () => now,
    );
    addTearDown(r.stop);
    return r;
  }

  Future<void> settle(DelegationReceiver r) async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await r.idle;
    }
  }

  Future<DelegationReceiver> run({List<Duration> delays = const []}) async {
    final r = receiver(delays: delays);
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    return r;
  }

  setUp(() {
    store = _Store();
    work = _Work();
    finished = [];
  });

  test(
    'a sent receipt is signed once, printed, and every step saved',
    () async {
      store.send('s1');
      await run();

      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
      expect(store.steps, [
        's1:received',
        's1:signing',
        's1:signed',
        's1:saved',
        's1:printing',
        's1:printed',
      ]);
      expect(store.docs['s1']!['status'], 'completed');
      expect(finished, ['s1:printed']);
    },
  );

  test(
    'receipts sent together are signed one at a time, oldest first',
    () async {
      store
        ..send('late', at: '2026-12-25T08:00:02')
        ..send('first', at: '2026-12-25T08:00:00')
        ..send('second', at: '2026-12-25T08:00:01');
      await run();

      expect(work.mostAtOnce, 1);
      expect(work.printed, ['first#1', 'second#2', 'late#3']);
    },
  );

  test('an older one that arrives later still goes first', () async {
    work.whileSigning = () {
      work.whileSigning = null;
      store
        ..send('last', at: '2026-12-25T08:00:03')
        ..notify()
        ..send('older', at: '2026-12-25T08:00:02')
        ..notify();
    };
    store.send('s1');
    await run();
    expect(work.printed, ['s1#1', 'older#2', 'last#3']);
  });

  test('stopped, or moved, while starting: only the latest counts', () async {
    final r = receiver();
    store.send('s1');
    final starting = r.listen(branchId: 'b1', deviceId: 'd1');
    await r.stop();
    await starting;
    await settle(r);
    expect(work.signed, isEmpty);

    final first = r.listen(branchId: 'b1', deviceId: 'd1');
    final second = r.listen(branchId: 'b1', deviceId: 'd1');
    await Future.wait([first, second]);
    await settle(r);
    expect(store.watching, 1);
    expect(work.signed, ['s1']);
  });

  test('one that arrives while another is handled waits its turn', () async {
    store.send('s1');
    final r = await run();
    store.send('s2', at: '2026-12-25T08:01:00');
    store.notify();
    await settle(r);
    expect(work.printed, ['s1#1', 's2#2']);
  });

  group('after a restart', () {
    Future<void> restartAt(
      DelegationStep step, {
      Map<String, dynamic> fields = const {},
    }) async {
      store.send(
        's1',
        fields: {
          'status': step.status,
          'step': step.name,
          if (step.isSigned)
            ...DelegationJob({'receiptType': 'NS'}).signedFields(
              _reply(41),
              at: now.subtract(const Duration(minutes: 1)),
            ),
          ...fields,
        },
      );
      await run();
    }

    test('received, not yet sent to RRA: signs', () async {
      await restartAt(DelegationStep.received);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
    });

    test(
      'stopped while RRA was answering: never signs, asks a person',
      () async {
        await restartAt(DelegationStep.signing);
        expect(work.signed, isEmpty);
        expect(work.printed, isEmpty);
        expect(store.docs['s1']!['step'], 'signUnknown');
        expect(store.docs['s1']!['status'], 'failed');
        expect(
          store.docs['s1']!['errorMessage'],
          DelegationReceiver.unknownMessage,
        );
      },
    );

    test('signed but not saved: saves and prints what RRA signed', () async {
      await restartAt(DelegationStep.signed);
      expect(work.signed, isEmpty);
      expect(work.savedAgain, ['s1#41']);
      expect(work.printed, ['s1#41']);
    });

    test('signed, and saving fails again: still prints', () async {
      work.saveError = StateError('disk full');
      await restartAt(DelegationStep.signed);
      expect(work.printed, ['s1#41']);
    });

    for (final step in [DelegationStep.saved, DelegationStep.printing]) {
      test('${step.name}: only prints', () async {
        await restartAt(step);
        expect(work.signed, isEmpty);
        expect(work.printed, ['s1#41']);
      });
    }

    test('the print had failed: prints', () async {
      await restartAt(DelegationStep.printFailed);
      expect(work.signed, isEmpty);
      expect(work.printed, ['s1#41']);
    });

    test('printed, but the status was left behind: just finished', () async {
      await restartAt(DelegationStep.printed, fields: {'status': 'processing'});
      expect(work.signed, isEmpty);
      expect(work.printed, isEmpty);
      expect(store.docs['s1']!['status'], 'completed');
    });

    test('a print nobody waits for any more is not made by surprise', () async {
      final old = {
        'signedAt': now.subtract(const Duration(days: 2)).toIso8601String(),
      };
      await restartAt(DelegationStep.saved, fields: old);
      expect(work.printed, isEmpty);
      expect(store.docs['s1']!['step'], 'printFailed');
      final steps = store.steps.length;
      store.notify();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(store.steps, hasLength(steps), reason: 'left alone after that');
    });

    test('an old failed print is left as it is, until asked for', () async {
      final old = {
        'signedAt': now.subtract(const Duration(days: 2)).toIso8601String(),
      };
      store.send(
        's1',
        fields: {
          'status': 'completed',
          'step': 'printFailed',
          ...DelegationJob({
            'receiptType': 'NS',
          }).signedFields(_reply(41), at: now),
          ...old,
        },
      );
      final r = await run();
      expect(store.steps, isEmpty);
      store.retry('s1');
      await settle(r);
      expect(work.printed, ['s1#41']);
    });

    test('left halfway by an older version: never signs', () async {
      store.send('s1', fields: {'status': 'processing', 'stepFor': null});
      await run();
      expect(work.signed, isEmpty);
      expect(store.docs['s1']!['step'], 'signUnknown');
    });
  });

  test('a job from an older till, without steps, is fulfilled', () async {
    store.docs['s1'] = {
      '_id': 's1',
      'transactionId': 's1',
      'branchId': 'b1',
      'receiptType': 'NS',
      'status': 'delegated',
      'delegatedAt': '2026-12-25T08:00:00',
    };
    await run();
    expect(work.printed, ['s1#1']);
  });

  test('a refund reusing its sale\'s job is a job of its own', () async {
    store.send('s1');
    final r = await run();
    store.send('s1', at: '2026-12-25T10:00:00', type: 'NR');
    store.notify();
    await settle(r);
    expect(work.printed, ['s1#1', 's1#2']);
  });

  group('when RRA does not sign', () {
    test('not reached: tries again by itself', () async {
      work.signErrors.add(RequestNotSentException('no route'));
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 5)]);
      await settle(r);
      expect(work.printed, ['s1#1']);
    });

    test('never reached: says why, keeps trying, and Retry works', () async {
      work.signErrors.addAll([
        for (var i = 0; i < 4; i++) RequestNotSentException('no route'),
      ]);
      store.send('s1');
      final r = await run(
        delays: [
          for (var i = 0; i < 3; i++) const Duration(milliseconds: 1),
          const Duration(minutes: 5),
        ],
      );
      await settle(r);
      expect(work.signed, isEmpty);
      expect(store.docs['s1']!['step'], 'signFailed');
      expect(store.docs['s1']!['errorMessage'], 'no route');
      expect(store.docs['s1']!['keepsTrying'], isTrue);

      store.retry('s1');
      await settle(r);
      expect(work.printed, ['s1#1']);
    });

    test('refused: says why, and does not try again', () async {
      work.signErrors.add(RequestRefusedException('Invalid TIN'));
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(work.signed, isEmpty);
      expect(store.docs['s1']!['step'], 'signFailed');
      expect(store.docs['s1']!['errorMessage'], 'Invalid TIN');
    });

    for (final (name, error) in [
      ('the answer never came', RequestOutcomeUnknownException('timeout')),
      ('the answer was broken', const FormatException('<html>')),
      ('something else broke', StateError('null reply')),
    ]) {
      test('$name: Retry does not sign it a second time', () async {
        work.signErrors.add(error);
        store.send('s1');
        final r = await run(delays: [const Duration(milliseconds: 2)]);
        expect(store.docs['s1']!['step'], 'signUnknown');
        store.retry('s1');
        await settle(r);
        expect(work.signed, isEmpty);
        expect(store.docs['s1']!['step'], 'signUnknown');
      });
    }

    test('longer than the last wait: keeps trying at that pace', () async {
      work.signErrors.addAll([
        for (var i = 0; i < 3; i++) RequestNotSentException('no route'),
      ]);
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(work.printed, ['s1#1']);
    });

    test(
      'something broke before the request: not signed, Retry signs',
      () async {
        work.early = StateError('EBM settings not loaded');
        store.send('s1');
        final r = await run();
        expect(store.docs['s1']!['step'], 'signFailed');
        expect(store.steps, isNot(contains('s1:signing')));

        work.early = null;
        store.retry('s1');
        await settle(r);
        expect(work.printed, ['s1#1']);
      },
    );

    test(
      'an error of our own after the request: unknown, not "safe"',
      () async {
        work.signErrors.add(Exception('could not save the counter'));
        store.send('s1');
        await run();
        expect(store.docs['s1']!['step'], 'signUnknown');
      },
    );

    test('someone switched branch first: nothing is sent, it waits', () async {
      var branch = 'b1';
      work.onWayToRra = () => branch = 'b2';
      store.send('s1');
      final r = DelegationReceiver(
        store: store,
        work: work,
        canServeBranch: (b) => b == branch,
      );
      addTearDown(r.stop);
      await r.listen(branchId: 'b1', deviceId: 'd1');
      await settle(r);
      expect(work.signed, isEmpty);
      expect(store.docs['s1']!['step'], 'received');

      work.onWayToRra = null;
      branch = 'b1';
      await r.listen(branchId: 'b1', deviceId: 'd1');
      await settle(r);
      expect(work.printed, ['s1#1']);
    });

    test('sent again before the request: only the new one is signed', () async {
      work.onWayToRra = () {
        work.onWayToRra = null;
        store.send('s1', at: '2026-12-25T10:00:00');
      };
      store.send('s1');
      final r = await run();
      store.notify();
      await settle(r);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
    });

    test('no reply reported at all: unknown', () async {
      work.silent = true;
      store.send('s1');
      await run();
      expect(store.docs['s1']!['step'], 'signUnknown');
      expect(work.printed, isEmpty);
    });
  });

  group('once RRA has signed', () {
    test('a failed print is retried alone', () async {
      work.printErrors.add(Exception('out of paper'));
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 5)]);
      await settle(r);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
    });

    test('a printer that stays off: signed, says why, Retry prints', () async {
      work.printErrors.add('printer off');
      store.send('s1');
      final r = await run();
      expect(store.docs['s1']!['status'], 'completed', reason: 'it is signed');
      expect(
        store.docs['s1']!['errorMessage'],
        'Signed, but not printed: printer off',
      );
      store.notify();
      await settle(r);
      expect(work.printed, isEmpty);

      store.retry('s1');
      await settle(r);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
    });

    for (final error in <Object>[
      StateError('could not save the row'),
      ReceiptSignedNotPrintedException(
        receiptType: 'CS',
        cause: Exception('no row'),
        response: _reply(1),
      ),
    ]) {
      test('${error.runtimeType} while saving still prints', () async {
        work.afterSigning = error;
        store.send('s1');
        await run();
        expect(work.signed, ['s1']);
        expect(work.printed, ['s1#1']);
      });
    }

    test('saving that failed is tried again, without printing twice', () async {
      work
        ..afterSigning = StateError('disk busy')
        ..saveError = StateError('disk busy');
      store.send('s1');
      final r = await run(
        delays: [for (var i = 0; i < 9; i++) const Duration(milliseconds: 4)],
      );
      expect(store.docs['s1']!['unsaved'], isTrue);
      work.saveError = null;
      await settle(r);
      await settle(r);
      expect(store.docs['s1']!['unsaved'], isFalse);
      expect(store.docs['s1']!['step'], 'printed');
      expect(work.savedAgain, isNotEmpty);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
    });

    test('a printer that never answers is not sent it twice', () async {
      work.printErrors.add(TimeoutException('spooler'));
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(store.docs['s1']!['step'], 'printFailed');
      expect(work.printed, isEmpty);
    });

    test('the same sale sent again prints that receipt, unsigned', () async {
      store.send('s1');
      final r = await run();
      store.send('s1', at: '2026-12-25T10:00:00');
      store.notify();
      await settle(r);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1', 's1#1']);
    });

    for (final keeps in [true, false]) {
      test(
        'replaced while RRA signed it${keeps ? '' : ', not kept at first'}',
        () async {
          work.whileSigning = () {
            work.whileSigning = null;
            store.send('s1', at: '2026-12-25T10:00:00');
          };
          if (!keeps) store.keepError = StateError('store busy');
          store.send('s1');
          final r = await run(delays: [const Duration(milliseconds: 5)]);
          store.notify();
          await settle(r);
          expect(work.signed, ['s1']);
          store.keepError = null;
          await settle(r);
          expect(work.signed, ['s1']);
          expect(work.printed, ['s1#1']);
        },
      );
    }

    test('RRA signed it, and saving fails for a while: signed once', () async {
      store
        ..failStep = DelegationStep.signed
        ..failSaved = 4;
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      await settle(r);
      expect(work.signed, ['s1']);
      expect(work.printed, ['s1#1']);
      expect(store.docs['s1']!['step'], 'printed');
    });

    test('cannot leave while signing, or with a reply still to save', () async {
      final could = <bool>[];
      late DelegationReceiver r;
      work.whileSigning = () => could.add(r.canLeave);
      store
        ..failStep = DelegationStep.signed
        ..failSaved = 1;
      r = await run(delays: [const Duration(milliseconds: 50)]);
      expect(r.canLeave, isTrue);
      store
        ..send('s1')
        ..notify();
      await pumpEventQueue();
      await r.idle;
      could.add(r.canLeave);
      await settle(r);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await settle(r);
      could.add(r.canLeave);
      expect(could, [false, false, true]);
      expect(store.docs['s1']!['step'], 'printed');
    });

    test('printed, but not noted: not printed again', () async {
      store.failStep = DelegationStep.printed;
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(work.printed, ['s1#1']);
      expect(store.docs['s1']!['step'], 'printed');
    });

    test('a receipt is saved again until it works, printed once', () async {
      work
        ..afterSigning = StateError('disk')
        ..saveError = StateError('disk')
        ..printErrors.add(TimeoutException('spooler'));
      store.send('s1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(work.savedAgain.length, greaterThan(1));
      work.saveError = null;
      await settle(r);
      expect(store.docs['s1']!['unsaved'], isFalse);
      expect(work.signed, ['s1']);
      expect(work.printed, isEmpty);
    });

    test('a person said RRA has it: left alone', () async {
      store.send('s1', fields: {'step': 'confirmed'});
      await run();
      expect(work.signed, isEmpty);
      expect(work.printed, isEmpty);
    });

    test('not being able to note it does not lose the reply', () async {
      store.failStep = DelegationStep.signed;
      store.send('s1');
      await run();
      expect(work.printed, ['s1#1']);
      expect(store.docs['s1']!['signedInvcNo'], 1);
    });
  });

  group('print only', () {
    void send(String id, {int? invoice, Map<String, dynamic>? fields}) =>
        store.send(
          id,
          fields: {
            'kind': 'print',
            'status': 'print_queued',
            if (invoice != null)
              ...DelegationJob({
                'receiptType': 'CS',
              }).signedFields(_reply(invoice), at: now),
            ...?fields,
          },
        );

    test('is printed, signed or plain, and never sent to RRA', () async {
      send('p1', invoice: 41);
      send('p2');
      await run();
      expect(work.signed, isEmpty);
      expect(work.savedAgain, isEmpty);
      expect(work.printed, unorderedEquals(['p1#41', 'p2#null']));
      expect(store.docs['p1']!['status'], 'print_done');
    });

    test('stopped halfway: printed after a restart', () async {
      send('p1', fields: {'status': 'print_working', 'step': 'printing'});
      await run();
      expect(work.printed, ['p1#null']);
    });

    test(
      'one that failed is not printed by a restart, only when asked',
      () async {
        work.printErrors.add(TimeoutException('spooler'));
        send('p1');
        final first = await run();
        expect(store.docs['p1']!['step'], 'printFailed');
        await first.stop();
        // Restarted, or back on this branch.
        final r = await run();
        expect(work.printed, isEmpty);
        store.docs['p1']!['status'] = 'print_queued';
        store.notify();
        await settle(r);
        expect(work.printed, ['p1#null']);
      },
    );

    test('handed over while the first computer still wrote to it: printed as '
        'signed', () async {
      send(
        'p1',
        invoice: 41,
        fields: {
          'status': 'print_failed',
          'step': 'printFailed',
          'stepFor': 'an earlier sending',
        },
      );
      await run();
      expect(work.printed, ['p1#41']);
    });

    test('no paper: says why, tries again, and Print again works', () async {
      work.printErrors.addAll([Exception('no paper'), Exception('no paper')]);
      send('p1');
      final r = await run(delays: [const Duration(milliseconds: 2)]);
      await settle(r);
      expect(store.docs['p1']!['status'], 'print_failed');
      expect(store.docs['p1']!['errorMessage'], 'no paper');
      expect(work.printed, isEmpty);
      store.docs['p1']!['status'] = 'print_queued';
      store.notify();
      await settle(r);
      expect(work.printed, ['p1#null']);
      store.notify();
      await settle(r);
      expect(work.printed, hasLength(1));
    });

    test('a day later it is not printed by surprise, only if asked', () async {
      // Never picked up, stopped halfway, and failed.
      for (final step in ['sent', 'printing', 'printFailed']) {
        store.send(
          step,
          at: '2026-12-23T08:00:00',
          fields: {
            'kind': 'print',
            'status': step == 'sent' ? 'print_queued' : 'print_working',
            'step': step,
          },
        );
      }
      final r = await run();
      expect(work.printed, isEmpty);
      for (final late in ['sent', 'printing']) {
        expect(store.docs[late]!['errorMessage'], 'Not printed in time.');
      }
      store.docs['printing']!
        ..['status'] = 'print_queued'
        ..['askedAgainFor'] = '2026-12-23T08:00:00';
      store.notify();
      await settle(r);
      expect(work.printed, ['printing#null']);
    });
  });

  test('a step that cannot be saved stops the job before RRA', () async {
    store.failStep = DelegationStep.received;
    store.send('s1');
    final r = await run(delays: [const Duration(milliseconds: 5)]);
    await settle(r);
    expect(work.signed, ['s1']);
    expect(work.printed, ['s1#1']);
  });

  test('jobs of another branch wait', () async {
    store.send('s1', branch: 'b2');
    await run();
    expect(store.steps, isEmpty);
  });

  test('a job deleted or replaced while it waited is skipped', () async {
    store.send('s1');
    final r = receiver();
    final old = store.open;
    store.send('s1', at: '2026-12-25T11:00:00', type: 'CS');
    r.enqueue(old);
    await settle(r);
    store.docs.clear();
    r.enqueue(old);
    await settle(r);
    expect(work.signed, isEmpty);
  });

  test('stopping drops what has not started', () async {
    final r = receiver();
    store
      ..send('s1')
      ..send('s2', at: '2026-12-25T08:00:01');
    r.enqueue(store.open);
    await r.stop();
    await settle(r);
    expect(work.signed, isEmpty);

    // Listening again finds them.
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.printed, ['s1#1', 's2#2']);
  });

  test('a waiting retry is dropped when it stops', () async {
    work.signErrors.add(RequestNotSentException('no route'));
    store.send('s1');
    // Long enough that a slow machine cannot reach it before the stop.
    final r = await run(delays: [const Duration(seconds: 1)]);
    await r.stop();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(work.signed, isEmpty);

    // Started again, it does not wait for someone to press Retry.
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.printed, ['s1#1']);
  });

  test('a job that fails after the stop is not tried again', () async {
    final r = receiver(delays: [const Duration(milliseconds: 2)]);
    work
      ..signErrors.add(RequestNotSentException('no route'))
      ..onWayToRra = () => unawaited(r.stop());
    store.send('s1');
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.signErrors, isEmpty, reason: 'it was tried once');
    expect(work.signed, isEmpty);

    // Listening again finds it.
    work.onWayToRra = null;
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.printed, ['s1#1']);
  });

  test('a lost stream or a stale subscription is survived', () async {
    final r = await run();
    store.breakStream();
    await settle(r);
    store.cancelError = StateError('Ditto closed');
    await r.stop();
    store.cancelError = null;
    store.send('s1');
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.printed, ['s1#1']);
  });

  test('whoever follows up is told why it did not work', () async {
    work.printErrors.add(Exception('No paper.'));
    store.send('s1');
    String? why;
    final r = receiver(
      onFinished: (job, _) async => why = job.doc['errorMessage'] as String?,
    );
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(why, contains('No paper.'));
  });

  test('a failing follow-up does not stop the queue', () async {
    store
      ..send('s1')
      ..send('s2', at: '2026-12-25T08:00:01');
    final r = receiver(onFinished: (_, _) async => throw StateError('mirror'));
    await r.listen(branchId: 'b1', deviceId: 'd1');
    await settle(r);
    expect(work.printed, ['s1#1', 's2#2']);
  });
}
