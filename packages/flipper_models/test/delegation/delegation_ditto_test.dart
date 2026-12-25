// Sending a receipt to another computer, and following it there, against a
// real local Ditto store in DQL_STRICT_MODE; skips unless LIBDITTOFFI_PATH
// points at the native library:
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/delegation/delegation_ditto_test.dart
import 'dart:async';
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/sync/capella/mixins/delegation_mixin.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

class _FakeDittoService extends Fake implements DittoService {
  _FakeDittoService(this.ditto);
  final Ditto? ditto;
  @override
  Ditto? get dittoInstance => ditto;
}

class _Sender with CapellaDelegationMixin {
  _Sender(Ditto? ditto) : dittoService = _FakeDittoService(ditto);
  @override
  final DittoService dittoService;
}

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  final skip = hasDitto
      ? false
      : 'set LIBDITTOFFI_PATH to run against a real Ditto store';

  late Directory dir;
  late Ditto ditto;
  late DittoDelegationJobStore store;
  late _Sender sender;

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_delegation');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeef1',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    store = DittoDelegationJobStore(() => ditto);
    sender = _Sender(ditto);
  });

  tearDown(() async {
    if (!hasDitto) return;
    await ditto.close();
    await dir.delete(recursive: true);
  });

  Future<void> send(String type, {String id = 'sale-1', String to = 'd1'}) =>
      sender.createDelegation(
        transactionId: id,
        branchId: 'b1',
        receiptType: type,
        subTotal: 1000,
        paymentType: 'CASH',
        selectedDelegationDeviceId: to,
        additionalData: {'originalInvoiceNumber': 5},
      );

  Future<Map<String, dynamic>?> sale() async {
    final r = await ditto.store.execute(
      "SELECT * FROM transactions WHERE _id = 'sale-1'",
    );
    return r.items.isEmpty
        ? null
        : Map<String, dynamic>.from(r.items.single.value);
  }

  test('a sale, then its refund: one document, two jobs', skip: skip, () async {
    await send('NS');
    final sold = (await store.read('sale-1'))!;
    expect(sold.step, DelegationStep.sent);
    expect(sold.originalInvoiceNumber, 5);

    await store.saveStep(sold, DelegationStep.received);
    // Pay pressed twice sends nothing new, and a refund has to wait.
    await send('NS');
    expect((await store.read('sale-1'))!.step, DelegationStep.received);
    await expectLater(send('NR'), throwsA(isA<DelegationNotSentException>()));

    await store.saveStep(
      sold,
      DelegationStep.printed,
      fields: {'signedInvcNo': 9},
    );
    expect((await store.read('sale-1'))!.doc['completedAt'], isNotNull);
    await send('NR');
    final refund = (await store.read('sale-1'))!;
    expect(refund.receiptType, 'NR');
    expect(refund.step, DelegationStep.sent);
    expect(refund.doc['signedInvcNo'], isNull);

    // A late write for the sale leaves the refund alone.
    await expectLater(
      store.saveStep(sold, DelegationStep.printFailed),
      throwsA(isA<DelegationReplacedException>()),
    );
    expect((await store.read('sale-1'))!.step, DelegationStep.sent);
  });

  test('a receipt RRA may have signed is not sent again', skip: skip, () async {
    await send('NS');
    await store.saveStep(
      (await store.read('sale-1'))!,
      DelegationStep.signUnknown,
    );
    await expectLater(
      send('NS'),
      throwsA(
        isA<DelegationNotSentException>().having(
          (e) => e.message,
          'message',
          contains('RRA'),
        ),
      ),
    );
  });

  test('a person answers for RRA, once', skip: skip, () async {
    for (final hasIt in [true, false]) {
      final id = 'sale-$hasIt';
      await send('NS', id: id);
      await store.saveStep(
        (await store.read(id))!,
        DelegationStep.signUnknown,
        fields: {'errorMessage': 'check'},
      );
      final asked = (await store.read(id))!;
      // Not a retry: that could sign it twice.
      expect(await store.retry(id), isFalse);
      expect(await store.answerUnknown(asked, hasIt: hasIt), isTrue);
      expect(await store.answerUnknown(asked, hasIt: hasIt), isFalse);
      final job = (await store.read(id))!;
      expect(await store.answerUnknown(job, hasIt: hasIt), isFalse);
      expect(
        (job.step, job.status),
        hasIt
            ? (DelegationStep.confirmed, 'completed')
            : (DelegationStep.received, 'delegated'),
      );
      expect(job.doc['errorMessage'], isNull);
      expect(
        job.doc['confirmedNS'],
        hasIt ? {'subTotal': job.doc['subTotal']} : null,
      );
    }
  });

  test('an answer about an earlier try does not count', skip: skip, () async {
    await send('NS');
    Future<DelegationJob> unknown() async {
      await store.saveStep(
        (await store.read('sale-1'))!,
        DelegationStep.signUnknown,
      );
      return (await store.read('sale-1'))!;
    }

    final asked = await unknown();
    // Someone else said "not there"; it was signed again and cut off again.
    expect(await store.answerUnknown(asked, hasIt: false), isTrue);
    await unknown();
    expect(await store.answerUnknown(asked, hasIt: false), isFalse);
    expect((await store.read('sale-1'))!.step, DelegationStep.signUnknown);
  });

  test('retry only wakes one that ended', skip: skip, () async {
    expect(await store.retry('nothing'), isFalse);
    await send('NS');
    expect(await store.retry('sale-1'), isFalse);
    for (final step in [
      DelegationStep.signFailed,
      DelegationStep.printFailed,
    ]) {
      await store.saveStep((await store.read('sale-1'))!, step);
      expect(await store.retry('sale-1'), isTrue);
      final job = (await store.read('sale-1'))!;
      expect((job.step, job.status), (step, 'delegated'));
    }
    await store.saveStep((await store.read('sale-1'))!, DelegationStep.printed);
    expect(await store.retry('sale-1'), isFalse);
  });

  test(
    'no longer wanted before it started: nothing is watched',
    skip: skip,
    () async {
      var heard = false;
      final sub = store
          .watch(branchId: 'b1', deviceId: 'd1')
          .listen((_) => heard = true);
      await sub.cancel();
      await send('NS');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(heard, isFalse);
    },
  );

  test('what RRA signed outlives the job it was for', skip: skip, () async {
    final reply = RwApiResponse(
      resultCd: '000',
      resultMsg: 'ok',
      usedInvcNo: 9,
    );
    await send('NS');
    final job = (await store.read('sale-1'))!;
    final fields = job.signedFields(reply, at: DateTime.utc(2026, 12, 25));
    await store.saveStep(job, DelegationStep.signFailed);
    await send('NS');
    // The first request was answered after all.
    await store.keepSigned(job, fields);
    final again = (await store.read('sale-1'))!;
    expect(again.step, DelegationStep.sent);
    expect(again.signedEarlier()!['signedInvcNo'], 9);
    await send('NS');
    expect((await store.read('sale-1'))!.sentAt, again.sentAt);
    await expectLater(
      sender.createDelegation(
        transactionId: 'sale-1',
        branchId: 'b1',
        receiptType: 'NS',
        subTotal: 2000,
      ),
      throwsA(isA<DelegationNotSentException>()),
    );
    // A copy has nothing to keep.
    await store.keepSigned(
      DelegationJob({'_id': 'sale-1', 'receiptType': 'CS'}),
      const {},
    );
  });

  test(
    'the computer sees its own unfinished jobs, as they change',
    skip: skip,
    () async {
      await send('NS');
      await send('NS', id: 'elsewhere', to: 'd2');
      final seen = StreamIterator(store.watch(branchId: 'b1', deviceId: 'd1'));
      addTearDown(seen.cancel);

      Future<List<String>> next(bool Function(List<DelegationJob>) want) async {
        while (await seen.moveNext()) {
          if (want(seen.current)) {
            return [for (final j in seen.current) '${j.id}:${j.step?.name}'];
          }
        }
        fail('stream ended');
      }

      expect(await next((j) => j.isNotEmpty), ['sale-1:sent']);
      final job = (await store.read('sale-1'))!;
      await store.saveStep(job, DelegationStep.printFailed);
      expect(await next((j) => j.single.step == DelegationStep.printFailed), [
        'sale-1:printFailed',
      ]);
      await store.saveStep(
        job,
        DelegationStep.printed,
        fields: {'unsaved': true},
      );
      expect(await next((j) => j.single.isUnsaved), ['sale-1:printed']);
      await store.saveStep(
        job,
        DelegationStep.signFailed,
        fields: {'unsaved': false, 'keepsTrying': true},
      );
      expect(await next((j) => j.single.keepsTrying), ['sale-1:signFailed']);
      await store.saveStep(
        job,
        DelegationStep.printed,
        fields: {'keepsTrying': null},
      );
      expect(await next((j) => j.isEmpty), isEmpty);
    },
  );

  test('only what RRA assigned is written on the sale', skip: skip, () async {
    // Before the sale itself has synced in.
    await store.recordOnSale(
      transactionId: 'sale-1',
      branchId: 'b1',
      fields: {'invoiceNumber': 7},
    );
    expect(await sale(), containsPair('invoiceNumber', 7));

    await ditto.store.execute(
      "UPDATE transactions SET status = 'parked', subTotal = 900 "
      "WHERE _id = 'sale-1'",
    );
    await store.recordOnSale(
      transactionId: 'sale-1',
      branchId: 'b1',
      fields: {'receiptPrinted': true},
    );
    final row = await sale();
    expect(row, containsPair('status', 'parked'));
    expect(row, containsPair('subTotal', 900));
    expect(row, containsPair('invoiceNumber', 7));
    expect(row, containsPair('receiptPrinted', true));
  });

  test('a store that fails means nothing was sent', skip: skip, () async {
    // Not a value Ditto can keep.
    await expectLater(
      sender.createDelegation(
        transactionId: 'sale-1',
        branchId: 'b1',
        receiptType: 'NS',
        subTotal: 1,
        paymentType: 'CASH',
        additionalData: {'bad': Object()},
      ),
      throwsA(isA<DelegationNotSentException>()),
    );
    expect(await store.read('sale-1'), isNull);
  });

  test('without Ditto: said, not swallowed', () async {
    await expectLater(
      _Sender(null).createDelegation(
        transactionId: 'sale-1',
        branchId: 'b1',
        receiptType: 'NS',
        subTotal: 1,
        paymentType: 'CASH',
      ),
      throwsA(isA<DelegationNotSentException>()),
    );
    final closed = DittoDelegationJobStore(() => null);
    await expectLater(closed.read('x'), throwsStateError);
    await expectLater(
      closed.watch(branchId: 'b1', deviceId: 'd1'),
      emitsError(isStateError),
    );
  });
}
