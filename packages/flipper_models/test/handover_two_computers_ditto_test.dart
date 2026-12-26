// Record handover on one computer while another one signs and prints, on a
// real Ditto store in DQL_STRICT_MODE; skips unless LIBDITTOFFI_PATH points at the
// native library:
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/handover_two_computers_ditto_test.dart
//
// Two stores only sync with a licence, so both computers' writes run on one
// store, in the order they reach the selling computer.
import 'dart:async';
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helpers/ticket_handover_mark.dart';
import 'package:flipper_models/helpers/ticket_review_actions.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:talker_flutter/talker_flutter.dart';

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

class _Service extends Fake implements DittoService {
  _Service(this.ditto);
  final Ditto ditto;
  @override
  Ditto? get dittoInstance => ditto;
}

class _Strategies extends Mock implements SyncStrategy {}

class _Capella extends Mock
    with CapellaTransactionMixin
    implements DatabaseSyncInterface {
  _Capella(Ditto ditto) : dittoService = _Service(ditto);
  @override
  final DittoService dittoService;
  @override
  final Talker talker = Talker();
}

Map<String, dynamic> _reviewed() => {
  '_id': 't1',
  'id': 't1',
  'branchId': 'b1',
  'agentId': 'a1',
  'status': AWAITING_HANDOVER,
  'ticketName': 'Table 1',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': 500.0,
  'cashReceived': 500.0,
  'customerChangeDue': 0.0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000',
  'updatedAt': '2026-12-03T08:00:00.000',
  'lastTouched': '2026-12-03T08:00:00.000',
};

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  final skip = hasDitto
      ? false
      : 'set LIBDITTOFFI_PATH to run against a real Ditto store';
  late Directory dir;
  late Ditto ditto;
  late _Capella capella;

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_handover');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeef7',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    await ditto.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc)',
      arguments: {'doc': _reviewed()},
    );
    capella = _Capella(ditto);
    final strategies = _Strategies();
    when(() => strategies.getStrategy(Strategy.capella)).thenReturn(capella);
    await getIt.reset();
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
  });

  tearDown(() async {
    if (!hasDitto) return;
    await sharedStoreObservers.clear();
    await ditto.close();
    await dir.delete(recursive: true);
    await getIt.reset();
  });

  Future<Map<String, dynamic>> row() async =>
      (await ticketRowOnStore(ditto.store, 't1'))!;

  Stream<List<ITransaction>> tickets() =>
      capella.openPosTicketsTransactionsStream(
        branchId: 'b1',
        removeAdjustmentTransactions: true,
        forceRealData: true,
        skipOriginalTransactionCheck: false,
        restrictToCurrentAgent: false,
        includeResumed: true,
      );

  Future<void> until(FutureOr<bool> Function() done) async {
    for (var i = 0; i < 200; i++) {
      if (await done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('gave up waiting');
  }

  for (final old in [false, true]) {
    test(
      'it stays completed after the ${old ? 'old' : 'current'} version '
      'signed it',
      skip: skip,
      () async {
        List<String>? listed;
        final sub = tickets().listen((l) => listed = [for (final t in l) t.id]);
        addTearDown(sub.cancel);
        await until(() => listed?.length == 1);

        await recordTicketHandover(
          transactionId: 't1',
          handoverByUserId: 'a1',
          store: ditto.store,
        );
        expect((await row())['status'], COMPLETE);
        await until(() => listed!.isEmpty);

        if (old) {
          // Before Store version 1.775 (#1106) it saved its own copy of the whole sale.
          await ditto.store.execute(
            'INSERT INTO transactions DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
            arguments: {
              'doc': {
                ..._reviewed(),
                'handoverAt': null,
                'handoverBy': null,
                'invoiceNumber': 9,
              },
            },
          );
        } else {
          await DittoDelegationJobStore(() => ditto).recordOnSale(
            transactionId: 't1',
            branchId: 'b1',
            fields: {'receiptType': 'NS', 'invoiceNumber': 9},
          );
        }
        await until(() async {
          expect(listed, isEmpty, reason: 'it must not come back to the list');
          final now = await row();
          return now['status'] == COMPLETE && now['invoiceNumber'] == 9;
        });
        final done = await row();
        expect(done['handoverBy'], 'a1');
        expect(done['handoverAt'], done[ticketHandedOverAtField]);
      },
    );
  }

  test(
    'undone while the app was closed: the list completes it',
    skip: skip,
    () async {
      await recordTicketHandover(
        transactionId: 't1',
        handoverByUserId: 'a1',
        store: ditto.store,
      );
      await ditto.store.execute(
        "UPDATE transactions SET status = 'awaitingHandover' WHERE _id = 't1'",
      );
      expect(await tickets().first, isEmpty);
      await until(() async => (await row())['status'] == COMPLETE);
    },
  );

  test('the first handover keeps its name and time', skip: skip, () async {
    for (final user in ['a1', 'a2']) {
      await recordTicketHandover(
        transactionId: 't1',
        handoverByUserId: user,
        store: ditto.store,
      );
    }
    final done = await row();
    expect(done['handoverBy'], 'a1');
    expect(done[ticketHandedOverByField], 'a1');
  });
}
