import 'dart:convert';

import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/delegation/delegation_job_test.dart

const _at = '2026-12-25T08:00:00.000';

DelegationJob _job({
  DelegationStep? step,
  String? status,
  String type = 'NS',
  Map<String, dynamic> extra = const {},
}) => DelegationJob({
  '_id': 'sale-1',
  'transactionId': 'sale-1',
  'branchId': 'b1',
  'receiptType': type,
  'delegatedAt': _at,
  'status': status ?? step?.status ?? 'delegated',
  if (step != null) ...{'step': step.name, 'stepFor': _at},
  ...extra,
});

void main() {
  test('older versions read a status they know for every step', () {
    expect(
      {for (final s in DelegationStep.values) s.name: s.status},
      {
        'sent': 'delegated',
        'received': 'processing',
        'signing': 'processing',
        'signed': 'processing',
        'saved': 'processing',
        'printing': 'processing',
        'printed': 'completed',
        // Signed: "failed" there would offer to sign it again.
        'printFailed': 'completed',
        'signFailed': 'failed',
        'signUnknown': 'failed',
        'confirmed': 'completed',
      },
    );
    expect(DelegationStep.values.where((s) => s.isSigned).map((s) => s.name), [
      'signed',
      'saved',
      'printing',
      'printed',
      'printFailed',
      'confirmed',
    ]);
    expect(DelegationStep.parse('from-a-newer-version'), isNull);
  });

  test('a step left by an earlier job of the same sale does not count', () {
    final refund = _job(
      step: DelegationStep.printed,
      extra: {
        'delegatedAt': '2026-12-25T10:00:00.000',
        'signedReply': '{"resultCd":"000","resultMsg":"ok"}',
      },
    );
    expect(refund.step, isNull);
    expect(refund.signedReply, isNull);
    expect(refund.key, 'sale-1@2026-12-25T10:00:00.000');
  });

  test("RRA's reply survives on the job, with its invoice number", () {
    final reply = RwApiResponse(
      resultCd: '000',
      resultMsg: 'ok',
      usedInvcNo: 42,
      data: Data(rcptNo: 7, totRcptNo: 9, rcptSign: 'SIGN'),
    );
    final job = _job(
      step: DelegationStep.signed,
      extra: _job().signedFields(reply, at: DateTime.utc(2026, 12, 25)),
    );
    expect(job.signedReply!.usedInvcNo, 42);
    expect(job.signedReply!.data!.rcptSign, 'SIGN');
    expect(job.signedAt, DateTime.utc(2026, 12, 25));
  });

  test('a print-only job keeps its reply whatever another computer wrote', () {
    // Handed to another computer while the first, offline, still wrote steps.
    final doc = {
      'delegatedAt': 'second',
      'stepFor': 'first',
      'step': 'printFailed',
      'signedReply': jsonEncode(
        RwApiResponse(resultCd: '000', resultMsg: 'ok'),
      ),
      'signedInvcNo': 41,
    };
    final job = DelegationJob({...doc, 'kind': DelegationJob.printKind});
    expect(job.step, isNull);
    expect(job.signedReply!.usedInvcNo, 41);
    // Of a sign job it is an earlier receipt's.
    expect(DelegationJob(doc).signedReply, isNull);
  });

  test('only a person can say whether RRA signed what an older version left '
      'failed', () {
    DelegationJob job(Map<String, dynamic> doc) =>
        DelegationJob({'delegatedAt': 'now', 'stepFor': 'now', ...doc});
    expect(job({'status': 'failed'}).mayBeSigned, isTrue);
    expect(job({'status': 'failed', 'step': 'sent'}).mayBeSigned, isTrue);
    expect(
      job({'status': 'failed', 'step': 'signUnknown'}).mayBeSigned,
      isTrue,
    );
    expect(
      job({'status': 'failed', 'step': 'signFailed'}).mayBeSigned,
      isFalse,
    );
    expect(job({'status': 'delegated'}).mayBeSigned, isFalse);
    expect(job({'status': 'failed', 'kind': 'print'}).mayBeSigned, isFalse);
  });

  test('reads what the sender put in, and copes with an older one', () {
    final job = _job(
      extra: {
        'receiptRowId': 'row',
        'additionalData': {
          'originalInvoiceNumber': 12.0,
          'till': {'refundReason': '06', 'paymentTypeCode': '06'},
        },
      },
    );
    expect(job.originalInvoiceNumber, 12);
    expect(job.senderTill.refundReason, '06');
    expect(job.receiptRowId, 'row');
    expect((job.transactionId, job.branchId), ('sale-1', 'b1'));

    final bare = DelegationJob({'transactionId': 'sale-2'});
    expect(bare.id, 'sale-2');
    expect(bare.status, '');
    expect(bare.receiptType, '');
    expect(bare.data, isEmpty);
    expect(bare.senderTill.refundReason, isNull);
    expect(bare.originalInvoiceNumber, isNull);
    expect(bare.signedAt, isNull);
  });

  test('a new job clears what the last one left behind', () {
    final job = _job(
      step: DelegationStep.printed,
      extra: {
        'signedReply': '{}',
        'errorMessage': 'x',
        ...DelegationJob.freshStep(_at),
      },
    );
    expect(job.step, DelegationStep.sent);
    expect(job.signedReply, isNull);
    expect(job.doc['errorMessage'], isNull);
  });

  group('sending a receipt again', () {
    final now = DateTime.parse(_at).add(const Duration(minutes: 5));
    DelegationResend again(
      DelegationJob? existing,
      String type, {
      DateTime? at,
      double? total,
    }) => delegationResend(
      existing: existing,
      receiptType: type,
      now: at ?? now,
      subTotal: total,
    );

    test('nothing sent before: send', () {
      expect(again(null, 'NS'), DelegationResend.send);
    });

    test('the same receipt, still on its way or signed, is not sent twice', () {
      expect(again(_job(), 'ns '), DelegationResend.alreadySent);
      for (final step in [
        DelegationStep.received,
        DelegationStep.signing,
        DelegationStep.signed,
        DelegationStep.printFailed,
        DelegationStep.printed,
      ]) {
        expect(
          again(_job(step: step), 'NS'),
          DelegationResend.alreadySent,
          reason: step.name,
        );
      }
    });

    test('another receipt of the sale waits for the one under way', () {
      expect(again(_job(), 'NR'), DelegationResend.busy);
      expect(
        again(_job(step: DelegationStep.signing), 'NR'),
        DelegationResend.busy,
      );
      expect(
        again(_job(step: DelegationStep.signUnknown), 'NR'),
        DelegationResend.busy,
      );
    });

    test('refunds and copies follow once the sale is done', () {
      final done = _job(step: DelegationStep.printed);
      expect(again(done, 'NR'), DelegationResend.send);
      expect(again(done, 'CS'), DelegationResend.send);
      // A second copy is a receipt of its own.
      expect(
        again(_job(step: DelegationStep.printed, type: 'CS'), 'CS'),
        DelegationResend.send,
      );
    });

    test('not signed can be sent again; unknown can not', () {
      expect(
        again(_job(step: DelegationStep.signFailed), 'NS'),
        DelegationResend.send,
      );
      expect(
        again(_job(step: DelegationStep.signUnknown), 'NS'),
        DelegationResend.unknown,
      );
    });

    test('a sale or refund not signed yet is not replaced by another', () {
      final failed = _job(step: DelegationStep.signFailed);
      expect(again(failed, 'CS'), DelegationResend.busy);
      expect(again(failed, 'NR'), DelegationResend.busy);
    });

    test('a copy that failed is in nobody\'s way', () {
      for (final step in [
        DelegationStep.signFailed,
        DelegationStep.signUnknown,
      ]) {
        final copy = _job(step: step, type: 'CS');
        expect(again(copy, 'NR'), DelegationResend.send);
        expect(again(copy, 'CS'), DelegationResend.send);
      }
    });

    test('a sale or refund signed earlier is never signed again', () {
      final reply = RwApiResponse(resultCd: '000', resultMsg: 'ok');
      final at = DateTime.utc(2026, 12, 25);
      // A copy made since has taken over the document.
      final job = _job(
        type: 'CS',
        step: DelegationStep.printed,
        extra: {
          'signedNS': _job(
            extra: {'subTotal': 1000},
          ).signedFields(reply, at: at)['signedNS'],
          'signedNR': _job(type: 'NR').signedFields(reply, at: at)['signedNR'],
        },
      );
      expect(again(job, 'NS', total: 1000), DelegationResend.alreadySent);
      expect(again(job, 'NR'), DelegationResend.alreadySent);
      expect(again(job, 'NS', total: 1500), DelegationResend.changed);
      expect(_job(type: 'CS').signedFields(reply, at: at), hasLength(3));
      expect(
        again(_job(step: DelegationStep.printed, type: 'NR'), 'NR'),
        DelegationResend.alreadySent,
      );
    });

    test('a sale changed after it was sent is not passed off as sent', () {
      final sent = _job(extra: {'subTotal': 1000});
      expect(again(sent, 'NS', total: 1500), DelegationResend.changed);
      expect(again(sent, 'NS', total: 1000), DelegationResend.alreadySent);
    });

    test('a receipt a person confirmed is signed', () {
      final job = _job(step: DelegationStep.confirmed);
      expect(job.step!.isSigned, isTrue);
      expect(job.status, 'completed');
      expect(again(job, 'NS'), DelegationResend.alreadySent);
    });

    test('and stays so after a copy took over the document', () {
      final job = _job(
        type: 'CS',
        step: DelegationStep.printed,
        extra: {
          'confirmedNS': {'subTotal': 1000},
        },
      );
      expect(again(job, 'NS', total: 1000), DelegationResend.alreadySent);
      expect(again(job, 'NS', total: 1500), DelegationResend.changed);
      expect(again(job, 'NR'), DelegationResend.send);
    });

    test('a receipt still being saved is not replaced', () {
      final job = _job(step: DelegationStep.printed, extra: {'unsaved': true});
      expect(again(job, 'NR'), DelegationResend.busy);
      expect(again(job, 'CS'), DelegationResend.busy);
      expect(again(job, 'NS'), DelegationResend.alreadySent);
    });

    test('one an older version left halfway stops blocking other receipts', () {
      final stuck = _job(status: 'processing', extra: {'updatedAt': _at});
      final later = now.add(const Duration(hours: 1));
      expect(again(stuck, 'NR'), DelegationResend.busy);
      expect(again(stuck, 'NR', at: later), DelegationResend.send);
      // RRA may have signed it, so never the same one.
      expect(again(stuck, 'NS', at: later), DelegationResend.alreadySent);
    });
  });

  test('the cashier is told why nothing was sent', () {
    expect(
      '${const DelegationNotSentException.notSaved()}',
      contains('was not completed'),
    );
    expect(
      '${const DelegationNotSentException.busy()}',
      contains('still waiting'),
    );
    expect(
      '${const DelegationNotSentException.changed()}',
      contains('different total'),
    );
    expect('${const DelegationReplacedException()}', contains('sent again'));
    expect(
      '${const DelegationNotSentException.checkRra()}',
      contains('Check whether RRA has it'),
    );
  });

  test('a print-only job never carries a status that means "sign it"', () {
    final job = DelegationJob({'kind': 'print', 'status': 'print_queued'});
    expect(job.isPrintOnly, isTrue);
    expect(job.isAskedFor, isTrue);
    for (final step in DelegationStep.values) {
      expect(job.statusFor(step), startsWith('print_'), reason: step.name);
    }
    final signing = _job();
    expect(signing.isAskedFor, isTrue);
    expect(signing.statusFor(DelegationStep.printed), 'completed');
  });

  test('a finished receipt can be shown; a test page and an unsigned job '
      'cannot', () {
    const reply = '{"resultCd":"000","resultMsg":"ok"}';
    expect(DelegationJob({'kind': 'print'}).hasPdf, isTrue);
    expect(DelegationJob({'kind': 'print', 'test': true}).hasPdf, isFalse);
    expect(
      _job(step: DelegationStep.signed, extra: {'signedReply': reply}).hasPdf,
      isTrue,
    );
    expect(_job(step: DelegationStep.signing).hasPdf, isFalse);
  });
}
