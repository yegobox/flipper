import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helpers/ticket_handover_mark.dart';
import 'package:flipper_models/helpers/ticket_resume_guard.dart';
import 'package:flipper_models/helpers/ticket_review_actions.dart';
import 'package:flipper_models/services/resume_transaction_service.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

// flutter test test/ticket_handover_record_test.dart
//
// "Handover recorded" was said also when the write changed nothing, and a
// ticket already paid and signed could be opened in the cart again.

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _Box extends Mock implements LocalStorage {}

class _Tickets extends Mock with CapellaTransactionMixin {
  _Tickets(this.fake);
  final FakeDitto fake;
  @override
  dynamic get dittoHandle => fake;
  @override
  DittoService get dittoService => throw UnimplementedError();
  @override
  final Talker talker = Talker();
}

Map<String, dynamic> _row(String? status) => {
  '_id': 't1',
  'id': 't1',
  'branchId': 'b1',
  'agentId': 'a1',
  'status': status,
  'ticketName': 'Table 1',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': 500,
  'cashReceived': 500,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000',
  'updatedAt': '2026-12-03T08:00:00.000',
  'lastTouched': '2026-12-03T08:00:00.000',
};

ITransaction _ticket(String status) => ITransaction(
  id: 't1',
  branchId: 'b1',
  status: status,
  transactionType: 'sale',
  paymentType: 'Cash',
  cashReceived: 500,
  customerChangeDue: 0,
  updatedAt: DateTime(2026, 12, 3),
  isIncome: true,
  isExpense: false,
  agentId: 'a1',
);

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  /// Runs before each write reaches the row, as another till's would.
  void Function()? beforeWrite;

  Map<String, dynamic> row() => ditto.store.docs('transactions').single;

  setUp(() async {
    await getIt.reset();
    registerFallbackValue(Strategy.capella);
    registerFallbackValue(_ticket(PARKED));
    ditto = FakeDitto();
    capella = _Capella();
    beforeWrite = null;
    final strategies = _Strategies();
    when(() => strategies.getStrategy(any())).thenReturn(capella);
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        status: any(named: 'status'),
        handoverBy: any(named: 'handoverBy'),
        handoverAt: any(named: 'handoverAt'),
        requireCurrentStatus: any(named: 'requireCurrentStatus'),
      ),
    ).thenAnswer((i) async {
      beforeWrite?.call();
      final named = i.namedArguments;
      await ditto.store.execute(
        'UPDATE transactions SET status = :s, handoverBy = :by '
        'WHERE _id = :id AND status = :was',
        arguments: {
          'id': named[#transactionId],
          's': named[#status],
          'by': named[#handoverBy],
          'was': named[#requireCurrentStatus],
        },
      );
    });
  });

  tearDown(() async {
    await sharedStoreObservers.clear();
    await getIt.reset();
  });

  Future<void> record([String user = 'a1']) => recordTicketHandover(
    transactionId: 't1',
    handoverByUserId: user,
    store: ditto.store,
  );

  group('recording a handover', () {
    // Moved by another till while the receipt was signed: it is signed now.
    for (final status in [AWAITING_HANDOVER, PENDING, PENDING_REVIEW]) {
      test('completes a ticket that is $status', () async {
        ditto.store.seed('transactions', _row(status));
        await record();
        expect(row()['status'], COMPLETE);
        expect(row()['handoverBy'], 'a1');
      });
    }

    test('completes one that moves between the read and the write', () async {
      ditto.store.seed('transactions', _row(AWAITING_HANDOVER));
      beforeWrite = () {
        beforeWrite = null;
        ditto.store.seed('transactions', _row(PENDING));
      };
      await record();
      expect(row()['status'], COMPLETE);
    });

    test('the first one keeps its name', () async {
      ditto.store.seed('transactions', _row(AWAITING_HANDOVER));
      await record();
      await record('a2');
      expect(row()['handoverBy'], 'a1');
    });

    test('a write that changes nothing is an error', () async {
      ditto.store.seed('transactions', _row(AWAITING_HANDOVER));
      when(
        () => capella.updateTransaction(
          transactionId: any(named: 'transactionId'),
          status: any(named: 'status'),
          handoverBy: any(named: 'handoverBy'),
          handoverAt: any(named: 'handoverAt'),
          requireCurrentStatus: any(named: 'requireCurrentStatus'),
        ),
      ).thenAnswer((_) async {});
      await expectLater(
        record(),
        throwsA(
          isA<TicketHandoverNotRecordedException>().having(
            (e) => '$e',
            'message',
            contains(AWAITING_HANDOVER),
          ),
        ),
      );
    });

    test('with no Ditto open it is an error', () async {
      await expectLater(
        recordTicketHandover(transactionId: 't1', handoverByUserId: 'a1'),
        throwsA(isA<TicketHandoverNotRecordedException>()),
      );
    });

    test('a parked or missing ticket is an error', () async {
      await expectLater(
        record(),
        throwsA(isA<TicketHandoverNotRecordedException>()),
      );
      ditto.store.seed('transactions', _row(PARKED));
      await expectLater(
        record(),
        throwsA(isA<TicketHandoverNotRecordedException>()),
      );
      expect(row()['status'], PARKED);
    });
  });

  group('a handover undone by an older copy', () {
    Stream<List<ITransaction>> tickets() =>
        _Tickets(ditto).openPosTicketsTransactionsStream(
          branchId: 'b1',
          removeAdjustmentTransactions: true,
          forceRealData: true,
          skipOriginalTransactionCheck: false,
          restrictToCurrentAgent: false,
        );

    setUp(
      () => ditto.store.seed('transactions', {
        ..._row(AWAITING_HANDOVER),
        ticketHandedOverAtField: '2026-12-03T09:00:00.000Z',
        ticketHandedOverByField: 'a1',
      }),
    );

    test('is not listed, and is completed again', () async {
      expect(await tickets().first, isEmpty);
      await pumpEventQueue();
      expect(row()['status'], COMPLETE);
      expect(row()['handoverBy'], 'a1');
      expect(row()['handoverAt'], '2026-12-03T09:00:00.000Z');
    });

    test(
      'is still not listed when that write fails, and tried again',
      () async {
        ditto.store.failOn = 'SET status';
        expect(await tickets().first, isEmpty);
        await pumpEventQueue();
        expect(row()['status'], AWAITING_HANDOVER);
        ditto.store.failOn = null;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        expect(row()['status'], COMPLETE);
      },
    );

    test('is completed when only the first tries fail', () async {
      ditto.store.failOn = 'SET status';
      final repair = repairHandedOverTicket(
        ditto.store,
        row(),
        waits: const [Duration(milliseconds: 20), Duration(milliseconds: 20)],
      );
      // A second one meanwhile leaves it to the first.
      await repairHandedOverTicket(ditto.store, row());
      expect(row()['status'], AWAITING_HANDOVER);
      ditto.store.failOn = null;
      await repair;
      expect(row()['status'], COMPLETE);
    });

    test('gives up after the last try, without throwing', () async {
      ditto.store.failOn = 'SET status';
      await repairHandedOverTicket(
        ditto.store,
        row(),
        waits: const [Duration.zero],
      );
      expect(row()['status'], AWAITING_HANDOVER);
    });

    test('a reviewed ticket without the mark is listed', () async {
      ditto.store.seed('transactions', _row(AWAITING_HANDOVER));
      expect(await tickets().first, hasLength(1));
      expect(row()['status'], AWAITING_HANDOVER);
    });
  });

  group('opening a ticket in the cart', () {
    setUp(() {
      final box = _Box();
      when(() => box.getUserId()).thenReturn('a1');
      when(() => box.getBranchId()).thenReturn('b1');
      when(() => box.readString(key: any(named: 'key'))).thenReturn('till-1');
      when(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});
      getIt.registerSingleton<LocalStorage>(box);
      when(
        () => capella.resumeSaleTicketFast(
          ticket: any(named: 'ticket'),
          agentId: any(named: 'agentId'),
          deviceId: any(named: 'deviceId'),
          branchId: any(named: 'branchId'),
          takeOver: any(named: 'takeOver'),
        ),
      ).thenAnswer((_) async {});
    });

    /// Opens a ticket this list shows as [listed] and the store as [stored].
    Future<ITransaction> open({required String listed, String? stored}) async {
      when(
        () => capella.getTransaction(id: 't1', branchId: 'b1'),
      ).thenAnswer((_) async => stored == null ? null : _ticket(stored));
      final ticket = _ticket(listed);
      await ResumeTransactionService.resume(
        ticket: ticket,
        branchId: 'b1',
        agentId: 'a1',
      );
      return ticket;
    }

    for (final paid in [PENDING_REVIEW, AWAITING_HANDOVER, COMPLETE]) {
      test('refuses one that is $paid, also from an old list', () async {
        for (final listed in [paid, PARKED]) {
          await expectLater(
            open(listed: listed, stored: paid),
            throwsA(
              isA<TicketAlreadyPaidException>().having(
                (e) => '$e',
                'message',
                contains('paid'),
              ),
            ),
          );
        }
        verifyNever(
          () => capella.resumeSaleTicketFast(
            ticket: any(named: 'ticket'),
            agentId: any(named: 'agentId'),
            deviceId: any(named: 'deviceId'),
            branchId: any(named: 'branchId'),
            takeOver: any(named: 'takeOver'),
          ),
        );
      });
    }

    // A credit sale is parked until it is repaid.
    test('opens a parked one, also when its row is not here', () async {
      expect((await open(listed: PARKED, stored: PARKED)).status, PENDING);
      expect((await open(listed: PARKED)).status, PENDING);
    });
  });
}
