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
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/delegation/send_receipt_to_print.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';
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

  test(
    'one an older version left failed is asked about, not retried',
    () async {
      await send('NS');
      final sent = (await store.read('sale-1'))!;
      // It only wrote the status; the step is not from it.
      await store.saveStep(sent, DelegationStep.signFailed);
      await ditto.store.execute(
        "UPDATE transaction_delegations SET stepFor = 'earlier' "
        "WHERE _id = 'sale-1'",
      );
      final failed = (await store.read('sale-1'))!;
      expect((failed.status, failed.step), ('failed', null));
      expect(await store.retry('sale-1'), isFalse);
      expect(await store.answerUnknown(failed, hasIt: false), isTrue);
      final job = (await store.read('sale-1'))!;
      expect((job.status, job.step), ('delegated', DelegationStep.received));
    },
    skip: skip,
  );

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

  test('handed on only when RRA cannot get it twice', skip: skip, () async {
    await send('NS');
    Future<DelegationJob> now() async => (await store.read('sale-1'))!;
    for (final (step, fields, may) in [
      (DelegationStep.received, const <String, dynamic>{}, false),
      (DelegationStep.signing, const <String, dynamic>{}, false),
      (DelegationStep.signUnknown, const <String, dynamic>{}, false),
      (DelegationStep.signFailed, const {'keepsTrying': true}, false),
      (DelegationStep.signFailed, const {'keepsTrying': null}, true),
    ]) {
      await store.saveStep(await now(), step, fields: fields);
      expect(await store.sendTo(await now(), 'office'), may, reason: '$step');
    }
    final moved = await now();
    expect(moved.doc['selectedDelegationDeviceId'], 'office');
    expect((moved.step, moved.status), (DelegationStep.sent, 'delegated'));
  });

  test(
    'a till sees what it sent, and what needs a person',
    skip: skip,
    () async {
      final from = delegationSenderId(ditto.deviceName);
      await send('NS');
      final since = DateTime.now().subtract(const Duration(days: 1));
      Future<List<String>> first(Stream<List<DelegationJob>> jobs) async => [
        for (final job in await jobs.first) job.id,
      ];
      Stream<List<DelegationJob>> trouble(String device, String sender) =>
          store.watchTrouble(
            branchId: 'b1',
            deviceId: device,
            sentFrom: sender,
            since: since,
          );
      Stream<List<DelegationJob>> sent(String sender) =>
          store.watchSent(branchId: 'b1', sentFrom: sender, since: since);
      expect(await first(sent(from)), ['sale-1']);
      expect(await first(sent('another')), isEmpty);
      // Waiting to be picked up concerns the till that sent it.
      expect(await first(trouble('x', from)), ['sale-1']);
      final job = (await store.read('sale-1'))!;
      final to = job.doc['selectedDelegationDeviceId'] as String;
      expect(await first(trouble(to, 'another')), isEmpty);
      await store.saveStep(job, DelegationStep.printFailed);
      expect(await first(trouble(to, 'another')), ['sale-1']);
      await store.saveStep(job, DelegationStep.printed);
      expect(await first(trouble(to, from)), isEmpty);
    },
  );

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

  test('computers that print say so, per branch', skip: skip, () async {
    final stations = PrinterStationStore(() => ditto);
    PrinterStation said(String id, String branch, String at) => PrinterStation(
      deviceId: id,
      branchId: branch,
      printer: 'POS-80',
      at: at,
    );
    await stations.announce(said('d1', 'b1', 'first'));
    await stations.announce(said('d2', 'b2', 'first'));
    final seen = StreamIterator(stations.watch('b1'));
    addTearDown(seen.cancel);
    await seen.moveNext();
    expect(seen.current.single.deviceId, 'd1');
    await stations.announce(said('d1', 'b1', 'second'));
    while (seen.current.single.at != 'second') {
      await seen.moveNext();
    }
    expect(seen.current.single.printer, 'POS-80');
  });

  test(
    'says which run of the app spoke for a computer before',
    skip: skip,
    () async {
      final stations = PrinterStationStore(() => ditto);
      Future<String?> say(String run) => stations.announce(
        PrinterStation(deviceId: 'shared', branchId: 'b1', at: run, run: run),
      );
      expect(await say('one'), isNull);
      expect(await say('two'), 'one');
      expect(await say('two'), 'two');
    },
  );

  test('computers cannot be watched without Ditto', () async {
    final stations = PrinterStationStore(() => null);
    // Not null: that would mean nobody was there before.
    await expectLater(
      stations.announce(
        const PrinterStation(deviceId: 'd1', branchId: 'b1', at: ''),
      ),
      throwsStateError,
    );
    await expectLater(stations.watch('b1'), emitsError(isA<StateError>()));
  });

  group('print only', () {
    final sale = ITransaction(
      id: 'sale-1',
      branchId: 'b1',
      agentId: 'a1',
      status: 'completed',
      transactionType: 'sale',
      paymentType: 'CASH',
      cashReceived: 1000,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 12, 25),
      isIncome: true,
      isExpense: false,
      subTotal: 1000,
      customerName: 'Aline',
    );
    final line = TransactionItem(
      name: 'Soap',
      qty: 1,
      price: 1000,
      prc: 1000,
      discount: 0,
      taxTyCd: 'B',
      ttCatCd: 'B',
      itemTyCd: '2',
      itemCd: 'RW1',
    );
    Future<DelegationJob> print({
      RwApiResponse? reply,
      List<TransactionItem>? items,
      DelegationJobStore? to,
    }) => TillFallbacks.runForJob(
      const TillFallbacks(paymentTypeCode: '01'),
      () async {
        final job = await receiptPrintJob(
          toDeviceId: 'd1',
          branchId: 'b1',
          businessId: 'biz',
          transaction: sale,
          transactionItems: items ?? [line],
          receiptType: 'NS',
          reply: reply,
        );
        await (to ?? store).sendToPrint(job);
        return job;
      },
    );

    test(
      'goes to the other computer, and is followed here',
      skip: skip,
      () async {
        await send('NS');
        final signed = await print(
          reply: RwApiResponse(resultCd: '000', resultMsg: 'ok', usedInvcNo: 9),
        );
        final plain = await print();
        expect({signed.id, plain.id, 'sale-1'}, hasLength(3));

        final waiting = await store
            .watch(branchId: 'b1', deviceId: 'd1')
            .firstWhere((jobs) => jobs.length == 3);
        final arrived = waiting.singleWhere((j) => j.id == signed.id);
        expect(arrived.signedReply!.usedInvcNo, 9);
        expect(arrived.senderTill.paymentTypeCode, '01');
        expect(arrived.data['itemSnapshots'], hasLength(1));
        expect(
          waiting.singleWhere((j) => j.id == plain.id).signedReply,
          isNull,
        );

        final seen = StreamIterator(store.watchJob(signed.id));
        addTearDown(seen.cancel);
        await seen.moveNext();
        expect(seen.current!.status, 'print_queued');
        await store.saveStep(arrived, DelegationStep.printFailed);
        while (seen.current!.step != DelegationStep.printFailed) {
          await seen.moveNext();
        }
        expect(seen.current!.status, 'print_failed');

        expect(await store.retry(signed.id), isTrue);
        final again = (await store.read(signed.id))!;
        expect((again.isAskedFor, again.isRetry), (true, true));
        expect(arrived.isRetry, isFalse);
        expect(await store.retry(signed.id), isFalse, reason: 'on its way');
        expect(await store.watchJob('gone').first, isNull);
      },
    );

    test('not sent is said', () async {
      final closed = DittoDelegationJobStore(() => null);
      final notSent = throwsA(isA<DelegationNotSentException>());
      await expectLater(print(to: closed), notSent);
      await expectLater(print(to: closed, items: []), notSent);
      await expectLater(closed.watchJob('x'), emitsError(isStateError));
    });
  });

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
