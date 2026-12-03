// The POS cart stream's first read, when it joins the shared cart observer.
//
// A stream that joins an observer already registered gets no initial result
// from Ditto, so its own seed read is the only way it sees the cart until the
// next matching write. One failed read must not leave checkout without a cart.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/pending_cart_seed_retry_test.dart

import 'package:async/async.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/sale_device_id.dart';
import 'package:flipper_models/sync/capella/mixins/transaction_mixin.dart';
import 'package:flipper_models/sync/shared_store_observers.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'support/fake_ditto.dart';

const _branch = 'branch-1';
const _till = 'till-1';

/// Capella's real cart stream, on a fake Ditto. [manageTransaction] is the
/// fallback the stream takes when its read finds no cart, so it is stubbed
/// here to show whether, and how often, the stream reached it.
class _Capella extends Mock with CapellaTransactionMixin {
  _Capella(this.handle);

  /// Null until Ditto "opens".
  dynamic handle;

  @override
  dynamic get dittoHandle => handle;

  @override
  final Talker talker = Talker();

  ITransaction? fallbackCart;
  int fallbackCalls = 0;

  @override
  Future<ITransaction?> manageTransaction({
    required String transactionType,
    required bool isExpense,
    required String branchId,
    String? shiftId,
    String status = PENDING,
    bool includeSubTotalCheck = false,
  }) async {
    fallbackCalls++;
    return fallbackCart;
  }
}

/// Just enough box for the sale device id: this till's id is stored.
class _Box extends Mock implements LocalStorage {
  @override
  String? getUserId() => null;

  @override
  String? readString({required String key}) =>
      key == kSaleDeviceIdStorageKey ? _till : null;
}

Map<String, dynamic> _cart(String id) => {
  '_id': id,
  'id': id,
  'branchId': _branch,
  'deviceId': _till,
  'agentId': 'agent-1',
  'status': PENDING,
  'isExpense': false,
  'isIncome': true,
  'transactionType': 'sale',
  'subTotal': 0,
  'cashReceived': 0,
  'customerChangeDue': 0,
  'paymentType': 'Cash',
  'createdAt': '2026-12-03T08:00:00.000Z',
  'updatedAt': '2026-12-03T08:00:00.000Z',
  'lastTouched': '2026-12-03T08:00:00.000Z',
};

/// Text only the cart query has, so a test can fail exactly its reads.
const _cartRead = 'deviceId = :deviceId';

void main() {
  late FakeDitto ditto;
  late _Capella capella;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_Box());
    ditto = FakeDitto();
    capella = _Capella(ditto);
  });

  tearDown(() async {
    await sharedStoreObservers.clear();
    await getIt.reset();
  });

  Stream<ITransaction> cart() => capella.pendingTransaction(
    branchId: _branch,
    transactionType: 'sale',
    isExpense: false,
  );

  Future<String> nextId(StreamQueue<ITransaction> queue) async =>
      (await queue.next.timeout(const Duration(seconds: 5))).id;

  int cartReads() => ditto.store.executed.where((sql) {
    return sql.contains(_cartRead) && sql.contains('lastTouched');
  }).length;

  test('a joining stream still gets the cart when its first read fails '
      'once', () async {
    ditto.store.seed('transactions', _cart('cart-1'));

    final pos = StreamQueue(cart());
    expect(await nextId(pos), 'cart-1');
    expect(ditto.store.liveObserverCount, 1);

    // The provider rebuilds while Ditto is busy: the new stream's read fails.
    ditto.store
      ..failOn = _cartRead
      ..failOnTimes = 1;
    final rebuilt = StreamQueue(cart());

    expect(await nextId(rebuilt), 'cart-1');
    expect(ditto.store.failOn, isNull, reason: 'the first read did fail');
    expect(
      ditto.store.liveObserverCount,
      1,
      reason: 'it joined the registered observer, so Ditto sent no result',
    );
    expect(capella.fallbackCalls, 0, reason: 'the retry found the cart');

    await pos.cancel();
    await rebuilt.cancel();
  });

  test('after three failed reads it falls back to manageTransaction', () async {
    ditto.store.failOn = _cartRead;
    capella.fallbackCart = ITransaction(
      id: 'cart-fallback',
      branchId: _branch,
      agentId: 'agent-1',
      status: PENDING,
      transactionType: 'sale',
      paymentType: 'Cash',
      cashReceived: 0,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 12, 3),
      isIncome: true,
      isExpense: false,
    );

    final pos = StreamQueue(cart());

    expect(await nextId(pos), 'cart-fallback');
    expect(cartReads(), 3);
    expect(capella.fallbackCalls, 1);

    await pos.cancel();
  });

  test('a stream cancelled while it waits to retry stops there', () async {
    ditto.store.failOn = _cartRead;

    final emitted = <String>[];
    final pos = cart().listen((txn) => emitted.add(txn.id));
    while (cartReads() == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await pos.cancel();

    await Future<void>.delayed(const Duration(seconds: 1));
    expect(cartReads(), 1, reason: 'no read after the stream was cancelled');
    expect(capella.fallbackCalls, 0, reason: 'nor a cart minted for nobody');
    expect(emitted, isEmpty);
  });

  test('a stream opened before Ditto waits for it', () async {
    capella.handle = null;
    ditto.store.seed('transactions', _cart('cart-1'));

    final pos = StreamQueue(cart());
    final first = nextId(pos);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    capella.handle = ditto;

    expect(await first, 'cart-1');
    await pos.cancel();
  });
}
