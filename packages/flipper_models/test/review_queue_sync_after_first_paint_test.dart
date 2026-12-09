// Screens that open a Capella transactions stream register its sync
// subscriptions only after they have painted (#1047). Registering is a
// synchronous FFI call on the UI isolate that took up to 60 s on a till while
// Ditto synced; made when the Review Queue's stream was created, it froze the
// screen before its first frame. Local rows do not need the subscription, so
// they still reach the screen first.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/review_queue_sync_after_first_paint_test.dart

import 'dart:async';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_models/sync/transaction_query_helpers.dart';
import 'package:flipper_models/sync/sync_subscription_after_paint.dart';
import 'package:flipper_models/sync/transaction_payment_records_sync.dart';
import 'package:flipper_models/sync/utils/kitchen_orders_store.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

const _branch = 'branch-1';
const _branchSql = 'SELECT * FROM transactions WHERE branchId = :branchId';

/// The branch subscription as registered: narrowed to the history window.
final _branchDql = prepareDqlSyncSubscription(_branchSql, {
  'branchId': _branch,
}).dql;

/// Capella's real streams, on a fake Ditto.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.fake);

  final Object fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  DittoService get dittoService =>
      throw UnimplementedError('tests go through dittoHandle');

  @override
  final Talker talker = Talker();
}

/// Sync that refuses the next [failures] registrations, as Ditto busy or
/// closing.
class _FlakySync extends FakeDittoSync {
  int failures = 0;

  @override
  FakeDittoSubscription registerSubscription(
    String dql, {
    Map<String, dynamic>? arguments,
  }) {
    if (failures > 0) {
      failures--;
      throw StateError('sync is down');
    }
    return super.registerSubscription(dql, arguments: arguments);
  }
}

class _Ditto {
  final store = FakeDittoStore();
  final sync = _FlakySync();
}

/// What a cold agent device does, in order: `read` for each local query,
/// `registered` when the sync subscription goes in.
final _events = <String>[];

class _LoggedStore extends FakeDittoStore {
  @override
  Future<FakeDittoResult> execute(
    String query, {
    Map<String, dynamic>? arguments,
  }) {
    _events.add('read');
    return super.execute(query, arguments: arguments);
  }
}

/// Peers send the agent's sale [replicationDelay] after the subscription is
/// registered, as Ditto does on a cold device; never before.
class _ReplicatingSync extends FakeDittoSync {
  _ReplicatingSync(this.store, this.sale);

  final FakeDittoStore store;
  final Map<String, dynamic> sale;
  static const replicationDelay = Duration(milliseconds: 300);

  @override
  FakeDittoSubscription registerSubscription(
    String dql, {
    Map<String, dynamic>? arguments,
  }) {
    _events.add('registered');
    Timer(replicationDelay, () => store.seed('transactions', sale));
    return super.registerSubscription(dql, arguments: arguments);
  }
}

class _ColdAgentDitto {
  _ColdAgentDitto(Map<String, dynamic> sale) {
    sync = _ReplicatingSync(store, sale);
  }

  final store = _LoggedStore();
  late final _ReplicatingSync sync;
}

Map<String, dynamic> _ticket(String id) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'agentId': 'agent-1',
  'status': PENDING_REVIEW,
  'ticketName': 'Table $id',
  'isExpense': false,
  'isIncome': true,
  'isOriginalTransaction': true,
  'transactionType': 'sale',
  'subTotal': 500,
  'cashReceived': 500,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'receiptType': 'NS',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

Stream<List<ITransaction>> _reviewQueue(_Capella capella) =>
    capella.reviewQueueTransactionsStream(
      branchId: _branch,
      removeAdjustmentTransactions: true,
      forceRealData: true,
      skipOriginalTransactionCheck: false,
    );

/// The rows reach their widgets, then the frame that shows them.
Future<void> _paint(WidgetTester tester) async {
  await tester.binding.delayed(Duration.zero);
  await tester.pump();
}

/// What the screen saw: the ids of each emission.
List<List<String>> _listen(Stream<List<ITransaction>> stream) {
  final seen = <List<String>>[];
  stream.listen((rows) => seen.add([for (final t in rows) t.id]));
  return seen;
}

void main() {
  setUp(resetTransactionPaymentRecordsSyncSubscriptionKeysForTest);
  tearDown(() async {
    resetTransactionPaymentRecordsSyncSubscriptionKeysForTest();
    await sharedStoreObservers.clear();
  });

  group('Review Queue', () {
    testWidgets('shows local rows and registers nothing before the paint', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox());
      final ditto = _Ditto();
      ditto.store.seed('transactions', _ticket('t1'));

      final seen = _listen(_reviewQueue(_Capella(ditto)));

      // Time passes with no frame: the local rows are out, nothing blocked.
      await tester.binding.delayed(const Duration(seconds: 1));
      expect(seen, isNotEmpty);
      expect(seen.first, ['t1']);
      expect(ditto.sync.registered, isEmpty);

      await tester.pump();
      expect(
        ditto.sync.registered.map((r) => r.dql),
        unorderedEquals([_branchDql, kTransactionPaymentRecordsAllSql]),
      );
      expect(
        ditto.sync.registered
            .firstWhere((r) => r.dql == _branchDql)
            .arguments?['branchId'],
        _branch,
      );
    });

    testWidgets('registers once, however often the screen opens', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox());
      final ditto = _Ditto();
      final capella = _Capella(ditto);

      // The badge and the screen, both before the paint.
      _listen(_reviewQueue(capella));
      _listen(_reviewQueue(capella));
      await _paint(tester);
      final branchRegistrations = ditto.sync.registered.where(
        (r) => r.dql == _branchDql,
      );
      expect(branchRegistrations, hasLength(1));

      // Reopened after the paint: already registered, nothing more.
      _listen(_reviewQueue(capella));
      await _paint(tester);
      expect(branchRegistrations, hasLength(1));
    });

    testWidgets('a failed registration lets the next screen try again', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox());
      final ditto = _Ditto()..sync.failures = 1;
      final capella = _Capella(ditto);

      _listen(_reviewQueue(capella));
      await _paint(tester);
      expect(
        ditto.sync.registered.where((r) => r.dql == _branchDql),
        isEmpty,
        reason: 'the first registration failed',
      );

      _listen(_reviewQueue(capella));
      expect(
        ditto.sync.registered.where((r) => r.dql == _branchDql),
        isEmpty,
        reason: 'the retry waits for the paint too',
      );
      await _paint(tester);
      expect(
        ditto.sync.registered.where((r) => r.dql == _branchDql),
        hasLength(1),
      );
    });
  });

  testWidgets('the transactions stream registers after the paint', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox());
    final ditto = _Ditto();

    // No box here: the stream gives up at its agent filter, after it
    // scheduled the subscription. Only the subscription is under test.
    _Capella(ditto)
        .transactionsStream(
          branchId: _branch,
          removeAdjustmentTransactions: false,
          skipOriginalTransactionCheck: true,
        )
        .listen((_) {}, onError: (_) {});
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(ditto.sync.registered, isEmpty);

    await tester.pump();
    expect(ditto.sync.registered.map((r) => r.dql), [_branchDql]);
  });

  testWidgets('transactions() registers after the paint', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final ditto = _Ditto();
    ditto.store.seed('transactions', _ticket('t1'));

    List<ITransaction>? rows;
    _Capella(
      ditto,
    ).transactions(id: 't1', branchId: _branch).then((r) => rows = r);
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(rows?.map((t) => t.id), ['t1'], reason: 'the read did not wait');
    expect(ditto.sync.registered, isEmpty);

    await tester.pump();
    expect(ditto.sync.registered.map((r) => r.dql), [_branchDql]);
  });

  testWidgets(
    'transactions(fetchRemote: true) re-reads only after the subscription is '
    'registered, so a cold agent device still gets its sales',
    (tester) async {
      await tester.pumpWidget(const SizedBox());
      _events.clear();
      const agent = 'agent-user-1';
      final ditto = _ColdAgentDitto({
        ..._ticket('s1'),
        'status': COMPLETE,
        'attributedAgentUserId': agent,
      });

      List<ITransaction>? rows;
      // The commission summary's read; includePending keeps the status
      // filter off the review-workflow setting, which needs an app boot.
      _Capella(ditto)
          .transactions(
            status: COMPLETE,
            includePending: true,
            attributedAgentUserId: agent,
            fetchRemote: true,
          )
          .then((r) => rows = r);

      // No frame comes (a minimized window): the paint wait runs out at 2 s,
      // after the whole 600 + 1200 ms re-read window would have passed.
      await tester.binding.delayed(const Duration(milliseconds: 1900));
      expect(rows, isNull, reason: 'the re-reads wait for the registration');
      expect(_events, ['read'], reason: 'only the immediate local read');

      await tester.binding.delayed(const Duration(seconds: 1));
      expect(_events, ['read', 'registered', 'read']);
      expect(rows?.map((t) => t.id), ['s1']);
      expect(
        ditto.sync.registered.single.dql,
        capellaTransactionsSyncSubscription(attributedAgentUserId: agent)!.dql,
      );
    },
  );

  testWidgets('the kitchen display registers after the paint', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final ditto = _Ditto();

    _Capella(
      ditto,
    ).kitchenOrdersStream(branchId: _branch).listen((_) {}, onError: (_) {});
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(ditto.sync.registered, isEmpty);

    await tester.pump();
    expect(
      ditto.sync.registered.map((r) => r.dql),
      unorderedEquals([
        prepareDqlSyncSubscription(kitchenOrdersBranchSubscriptionDql, {
          'branchId': _branch,
        }).dql,
        _branchDql,
      ]),
    );
  });

  group('registerSyncSubscriptionAfterFirstPaint', () {
    testWidgets('each Ditto session registers its own', (tester) async {
      await tester.pumpWidget(const SizedBox());
      final first = _Ditto();
      final second = _Ditto();

      for (final ditto in [first, second]) {
        registerSyncSubscriptionAfterFirstPaint(
          ditto,
          _branchSql,
          arguments: {'branchId': _branch},
          label: 'test',
        );
      }
      await _paint(tester);

      expect(first.sync.registered, hasLength(1));
      expect(second.sync.registered, hasLength(1));
    });

    testWidgets('callers before the paint share one attempt, and its end', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox());
      final ditto = _Ditto()..sync.failures = 1;
      Future<void> register() => registerSyncSubscriptionAfterFirstPaint(
        ditto,
        _branchSql,
        arguments: {'branchId': _branch},
        label: 'test',
      );

      final first = register();
      final second = register();
      expect(identical(first, second), isTrue);

      var done = false;
      first.then((_) => done = true);
      await _paint(tester);
      expect(done, isTrue, reason: 'a failed attempt completes it too');
      expect(ditto.sync.registered, isEmpty);

      // The failure freed the key: the next caller makes a new attempt.
      final retry = register();
      expect(identical(retry, first), isFalse);
      await _paint(tester);
      expect(ditto.sync.registered, hasLength(1));

      // Registered: later callers get the finished attempt.
      expect(identical(register(), retry), isTrue);
    });

    test('no Ditto, nothing to register', () async {
      await registerSyncSubscriptionAfterFirstPaint(
        null,
        _branchSql,
        label: 'test',
      );
    });
  });
}
