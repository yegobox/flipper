import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/send_receipt_to_print.dart';
import 'package:flipper_services/data_connector_session_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/delegation/test_print_job_test.dart

class _Box extends Mock implements LocalStorage {}

class _Store extends Fake implements DelegationJobStore {
  final sent = <DelegationJob>[];

  @override
  Future<void> sendToPrint(DelegationJob job) async => sent.add(job);
}

void main() {
  test('a test print goes to that computer, and nothing gets signed', () async {
    final store = _Store();
    final job = await sendTestPrint(
      store: store,
      toDeviceId: 'counter',
      branchId: 'b1',
      lines: ['TEST', 'From Till 2'],
    );
    expect(store.sent, [same(job)]);
    expect(job.isTest, isTrue);
    expect(job.isPrintOnly, isTrue);
    expect(job.status, DelegationJob.printQueued);
    expect(job.step, DelegationStep.sent);
    expect(job.canGoElsewhere, isTrue);
    expect(job.doc['selectedDelegationDeviceId'], 'counter');
    expect(job.data['page'], ['TEST', 'From Till 2']);
    // Older versions sign what is "delegated".
    expect(job.status, isNot('delegated'));
  });

  test('a till is known by its device, else its install, else its name', () {
    addTearDown(getIt.reset);
    expect(delegationSenderId('macos'), 'macos');
    final box = _Box();
    getIt.registerSingleton<LocalStorage>(box);
    when(box.getThisDeviceId).thenReturn(null);
    when(
      () => box.readString(key: DataConnectorSessionService.installIdKey),
    ).thenReturn('');
    expect(delegationSenderId('macos'), 'macos');
    when(
      () => box.readString(key: DataConnectorSessionService.installIdKey),
    ).thenReturn('install-1');
    expect(delegationSenderId('macos'), 'install-1');
    when(box.getThisDeviceId).thenReturn('d1');
    expect(delegationSenderId('macos'), 'd1');
  });
}
