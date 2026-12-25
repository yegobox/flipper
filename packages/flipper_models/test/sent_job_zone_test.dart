import 'dart:async';

import 'package:flipper_models/helpers/till_fallbacks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/repository/local_storage.dart';
import 'package:supabase_models/brick/repository/sent_job_zone.dart';

// flutter test test/sent_job_zone_test.dart
//
// A branch switch while this computer signs another till's receipt must not
// sign, count or print it under the new branch.
void main() {
  test('the job keeps its branch; everyone else sees the open one', () async {
    final box = SharedPreferenceStorage();
    final gate = Completer<void>();
    final job = TillFallbacks.runForJob(
      const TillFallbacks(refundReason: '06'),
      () async {
        await gate.future;
        return (
          box.getBranchId(),
          box.getBusinessId(),
          TillFallbacks.current.refundReason,
        );
      },
      branchId: 'b1',
      businessId: 'biz1',
    );
    expect(box.getBranchId(), isNull);
    expect(TillFallbacks.isForAnotherTill, isFalse);
    gate.complete();
    expect(await job, ('b1', 'biz1', '06'));
  });

  test('what a job leaves running goes back to this till', () async {
    final kept = SentJobZone.afterwards;
    addTearDown(() => SentJobZone.afterwards = kept);
    // A listener first created inside a job, read long after it.
    late String? Function() listener;
    await SentJobZone(branchId: 'b1').run(() async {
      listener = Zone.current.bindCallback(() => SentJobZone.current?.branchId);
    });
    expect(listener(), 'b1', reason: 'the stock report is still the job\'s');
    SentJobZone.afterwards = Duration.zero;
    expect(listener(), isNull);
  });
}
