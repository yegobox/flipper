import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/transaction_delegation.model.dart';
import 'package:supabase_models/brick/repository/sent_job_zone.dart';

// flutter test test/sent_job_zone_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

void main() {
  test('only what a sent receipt starts sees the till that sent it', () async {
    final usual = SentJobZone.afterwards;
    addTearDown(() => SentJobZone.afterwards = usual);
    final job = SentJobZone(branchId: 'b2', businessId: 'biz2', till: 'Till 2');
    final later = Completer<void>();
    late Future<String?> after;

    expect(SentJobZone.current, isNull);
    await job.run(() async {
      await Future<void>.delayed(Duration.zero);
      expect(SentJobZone.current, same(job));
      // The stock report goes on after the receipt is done.
      after = later.future.then((_) => SentJobZone.current?.branchId);
    });
    expect(SentJobZone.current, isNull);
    later.complete();
    expect(await after, 'b2');
  });

  test('something it left running sees this till again in time', () async {
    final usual = SentJobZone.afterwards;
    addTearDown(() => SentJobZone.afterwards = usual);
    SentJobZone.afterwards = Duration.zero;
    final later = Completer<void>();
    late Future<SentJobZone?> after;
    await SentJobZone(branchId: 'b2').run(() async {
      after = later.future.then((_) => SentJobZone.current);
    });
    later.complete();
    expect(await after, isNull);
  });

  test('a failed receipt is over too', () async {
    await expectLater(
      SentJobZone().run<void>(() async => throw StateError('no')),
      throwsStateError,
    );
    expect(SentJobZone.current, isNull);
  });

  test('a step counts only for the sending it was written for', () {
    TransactionDelegation read(String stepFor) =>
        TransactionDelegation.fromJson({
          'id': 'sale-1',
          'transactionId': 'sale-1',
          'branchId': 'b1',
          'status': 'completed',
          'receiptType': 'NR',
          'paymentType': 'CASH',
          'delegatedFromDevice': 'till-2',
          'delegatedAt': '2026-12-25T10:00:00',
          'step': 'printFailed',
          'stepFor': stepFor,
        });
    final job = read('2026-12-25T10:00:00');
    expect(job.step, 'printFailed');
    expect(job.copyWith(status: 'failed').step, 'printFailed');
    // Left by the sale this refund reuses the document of.
    expect(read('2026-12-25T08:00:00').step, isNull);
  });
}
