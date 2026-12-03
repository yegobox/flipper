import 'package:async/async.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

/// Capella's real open-tickets stream, on a fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  final FakeDitto fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  final Talker talker = Talker();
}

const _branch = 'branch-1';

Map<String, dynamic> _ticket(String id, {double subTotal = 500}) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'agentId': 'agent-1',
  'status': PARKED,
  'ticketName': 'Table $id',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': subTotal,
  'cashReceived': 0,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  setUp(() {
    ditto = FakeDitto();
    capella = _Capella(ditto);
  });

  tearDown(() => sharedStoreObservers.clear());

  Stream<List<ITransaction>> tickets() =>
      capella.openPosTicketsTransactionsStream(
        branchId: _branch,
        removeAdjustmentTransactions: true,
        forceRealData: true,
        skipOriginalTransactionCheck: false,
        restrictToCurrentAgent: false,
      );

  /// The ids in the stream's next emission that satisfies [test].
  Future<List<String>> nextIds(
    StreamQueue<List<ITransaction>> queue, [
    bool Function(List<String>) test = _any,
  ]) async {
    while (true) {
      final ids = [
        for (final t in await queue.next.timeout(const Duration(seconds: 5)))
          t.id,
      ];
      if (test(ids)) return ids;
    }
  }

  test('a rebuilt Tickets stream rejoins the registered observer', () async {
    ditto.store.seed('transactions', _ticket('t1'));

    final first = StreamQueue(tickets());
    expect(await nextIds(first), ['t1']);
    expect(ditto.store.liveObserverCount, 1);

    // The provider rebuilds: the old stream is cancelled, a new one listens.
    await first.cancel();
    final rebuilt = StreamQueue(tickets());

    // Seeded by its own execute, since a joiner gets no initial result.
    expect(await nextIds(rebuilt), ['t1']);
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'registering again is the synchronous call that froze tills',
    );

    // And it still hears every change through the shared observer.
    await ditto.store.execute(
      'INSERT INTO transactions DOCUMENTS (:doc)',
      arguments: {'doc': _ticket('t2')},
    );
    expect(
      await nextIds(rebuilt, (ids) => ids.length == 2),
      unorderedEquals(['t1', 't2']),
    );

    await rebuilt.cancel();
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'kept for the POS linger after the last listener leaves',
    );
  });

  test('two Tickets streams at once share one observer', () async {
    ditto.store.seed('transactions', _ticket('t1'));

    final badge = StreamQueue(tickets());
    final list = StreamQueue(tickets());
    expect(await nextIds(badge), ['t1']);
    expect(await nextIds(list), ['t1']);
    expect(ditto.store.liveObserverCount, 1);

    await badge.cancel();
    await list.cancel();
  });
}

bool _any(List<String> _) => true;
