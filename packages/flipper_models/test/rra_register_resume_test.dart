import 'dart:async';

import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/sync/utils/hotel_room_rra.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'support/memory_rra_reg_store.dart';
import 'support/recording_tax_api.dart';

// flutter test --no-pub test/rra_register_resume_test.dart
//
// Tracked RRA registration (products, imports, purchases, bulk): every step is
// recorded in Ditto, a silent RRA is reported at once with no retry, and a
// half-registered item is finished later instead of re-created.

class _FakeAnalytics extends Mock implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];
  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async => events.add((eventName, properties));

  List<Map<String, Object?>> of(String name) => [
    for (final e in events)
      if (e.$1 == name) e.$2,
  ];
}

class _FakeRepo extends Mock implements Repository {}

class _FakeTimer implements Timer {
  bool cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled;
  @override
  int get tick => 0;
}

/// Another till's claim wins the merge: every lease written here comes back
/// as the other till's.
class _RacingStore extends MemoryRraRegStore {
  _RacingStore(super.order);

  @override
  Future<void> write(
    String variantId, {
    String? state,
    double? openingQty,
    int? sarNo,
    bool? ebmSynced,
    bool? stockSynchronized,
    String? stockIn,
    int? tin,
    String? bhfId,
    String? leaseBy,
    DateTime? leaseUntil,
  }) async {
    await super.write(
      variantId,
      state: state,
      openingQty: openingQty,
      sarNo: sarNo,
      ebmSynced: ebmSynced,
      stockSynchronized: stockSynchronized,
      stockIn: stockIn,
      tin: tin,
      bhfId: bhfId,
      leaseBy: leaseBy == null ? null : 'other-till',
      leaseUntil: leaseUntil,
    );
  }
}

/// Fails the reads, or the writes that set any of [failKeys], the way a
/// Ditto that is closed or has no document yet does.
class _FaultyStore extends MemoryRraRegStore {
  _FaultyStore(super.order);

  bool failReads = false;
  final Set<String> failKeys = {};

  @override
  Future<RraRegSnapshot?> read(String variantId) {
    if (failReads) throw RraCheckpointException('read failed');
    return super.read(variantId);
  }

  @override
  Future<void> write(
    String variantId, {
    String? state,
    double? openingQty,
    int? sarNo,
    bool? ebmSynced,
    bool? stockSynchronized,
    String? stockIn,
    int? tin,
    String? bhfId,
    String? leaseBy,
    DateTime? leaseUntil,
  }) async {
    final keys = {
      if (state != null) 'rraRegState:$state',
      if (sarNo != null) 'rraSarNo',
      if (stockIn != null) 'rraStockIn:$stockIn',
      if (tin != null) 'tin',
      if (leaseBy != null) 'rraLeaseBy',
    };
    if (keys.any(failKeys.contains)) {
      order.add('write-failed:${keys.join(',')}');
      throw RraCheckpointException('write failed');
    }
    await super.write(
      variantId,
      state: state,
      openingQty: openingQty,
      sarNo: sarNo,
      ebmSynced: ebmSynced,
      stockSynchronized: stockSynchronized,
      stockIn: stockIn,
      tin: tin,
      bhfId: bhfId,
      leaseBy: leaseBy,
      leaseUntil: leaseUntil,
    );
  }
}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

final _ebm = Ebm(
  bhfId: '04',
  tinNumber: 122010961,
  dvcSrlNo: '1',
  businessId: 'biz',
  branchId: 'b1',
  mrc: '',
  taxServerUrl: 'http://vsdc/',
  ebmEnabled: true,
);

Variant _goods({String id = 'v1', double stock = 10, String branchId = 'b1'}) =>
    Variant(
      id: id,
      name: 'Juice',
      branchId: branchId,
      itemCd: 'RW2CTBJ000000${id.length}',
      itemClsCd: '5020230602',
      itemNm: 'Juice',
      itemTyCd: '2',
      taxTyCd: 'B',
      supplyPrice: 100,
      retailPrice: 150,
      stockId: 's-$id',
      stock: Stock(id: 's-$id', branchId: branchId, currentStock: stock),
    );

Variant _service({String id = 'v1'}) => Variant(
  id: id,
  name: '107',
  branchId: 'b1',
  itemCd: 'RW2NTBJ0000001',
  itemClsCd: '90101500',
  itemNm: '107',
  itemTyCd: '3',
  taxTyCd: 'B',
  retailPrice: 50000,
);

void main() {
  late List<String> order;
  late RecordingTaxApi tax;
  late MemoryRraRegStore store;
  late _FakeRepo repo;
  late _FakeAnalytics analytics;
  late List<(Duration, void Function(), _FakeTimer)> timers;
  late int sarCounter;
  late Map<String, Variant> variants;
  late Map<String, Stock> stocks;

  setUpAll(() {
    registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
    registerFallbackValue(Sar(sarNo: 0, branchId: 'b1'));
    registerFallbackValue(Strategy.capella);
  });

  setUp(() async {
    await services_locator.getIt.reset();
    resetRraRegisterState();
    // Background runs claim a variant, then wait for other tills' claims.
    rraLeaseSettle = Duration.zero;
    LocalMode.debugSet(false);
    order = [];
    tax = RecordingTaxApi(order);
    store = MemoryRraRegStore(order);
    repo = _FakeRepo();
    analytics = _FakeAnalytics();
    services_locator.getIt.registerSingleton<ProductAnalytics>(analytics);
    when(
      () => repo.upsert<Variant>(any()),
    ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    sarCounter = 100;
    rraSarAllocator = ({required repository, required branchId, ditto}) async {
      // Read, yield, write back: two runs at once would share a number
      // unless the caller serialises them.
      final current = sarCounter;
      await Future<void>.delayed(Duration.zero);
      sarCounter = current + 1;
      order.add('sar:$sarCounter');
      return Sar(sarNo: sarCounter, branchId: branchId);
    };
    timers = [];
    rraResumeTimer = (duration, callback) {
      final timer = _FakeTimer();
      timers.add((duration, callback, timer));
      return timer;
    };
    variants = {};
    stocks = {};
  });

  tearDown(() async {
    resetRraRegisterState();
    LocalMode.debugSet(false);
    await services_locator.getIt.reset();
  });

  Future<void> save(
    Variant v, {
    String trigger = 'save',
    bool itemOnly = false,
    double? openingQtyOverride,
    bool track = true,
  }) => registerVariantWithRraForAdd(
    repository: repo,
    branchId: 'b1',
    variantToSave: v,
    variantInput: v,
    serverUrl: 'http://vsdc/',
    ebm: _ebm,
    tax: tax,
    store: store,
    trackRegState: track,
    trigger: trigger,
    itemOnly: itemOnly,
    openingQtyOverride: openingQtyOverride,
  );

  RraRegisterDeps deps({
    Future<bool> Function(String)? supports,
    Future<Ebm?> Function(String)? loadEbm,
  }) => RraRegisterDeps(
    tax: tax,
    repository: repo,
    store: store,
    loadEbm: loadEbm ?? (_) async => _ebm,
    getVariant: (id) async => variants[id],
    getStock: (id) async => stocks[id],
    currentBranchId: () => 'b1',
    supports: supports ?? (_) async => true,
  );

  Future<RraResumeOutcome> resume(
    String id, {
    String trigger = 'sweep',
    RraRegisterDeps? with_,
  }) => resumeRraRegistration(
    id,
    branchId: 'b1',
    trigger: trigger,
    deps: with_ ?? deps(),
  );

  group('a silent RRA on save', () {
    test('999 on saveItems: one call, no wait, resumable, one resume '
        'scheduled', () async {
      tax.itemReplies
        ..clear()
        ..add(noReply());
      await expectLater(
        save(_goods()).timeout(const Duration(seconds: 1)),
        throwsA(isA<RraNotAnsweringException>()),
      );
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 0);
      expect(tax.masterCount, 0);
      expect(store.state('v1'), RraRegState.pending);
      expect(store.openingQty('v1'), 10);
      expect(timers.single.$1, const Duration(seconds: 60));

      final failed = analytics.of(AnalyticsEvents.rraItemFailed).single;
      expect(failed['trigger'], 'save');
      expect(failed['attempt'], 1);
      expect(failed['result_cd'], '999');
      expect(failed['error_type'], 'RraNotAnsweringException');
      expect(failed['stage'], 'saveItems');
    });

    for (final thrown in <Object Function()>[
      () => RequestOutcomeUnknownException('Received timeout occurred'),
      () => RequestNotSentException('Connection timeout occurred'),
    ]) {
      final error = thrown();
      test(
        'a thrown ${error.runtimeType} is not answering, never retried',
        () async {
          tax.itemReplies
            ..clear()
            ..add(error);
          final caught = await save(_goods())
              .timeout(const Duration(seconds: 1))
              .then<Object?>((_) => null, onError: (Object e) => e);
          expect(caught, isA<RraNotAnsweringException>());
          expect((caught as RraNotAnsweringException).cause, same(error));
          expect(caught.resultCd, '999');
          expect(tax.itemCount, 1);
          expect(timers, hasLength(1));
        },
      );
    }

    test('a refused request and a real RRA code stay final', () async {
      tax.itemReplies
        ..clear()
        ..add(RequestRefusedException('Error sending POST request: 400'));
      await expectLater(
        save(_goods()),
        throwsA(isA<RequestRefusedException>()),
      );
      tax.itemReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'Invalid'));
      final caught = await save(
        _goods(),
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(caught, isA<RraRegistrationException>());
      expect(caught, isNot(isA<RraNotAnsweringException>()));
      expect(timers, isEmpty);
      expect(tax.itemCount, 2);
      // The second failure is the second attempt.
      expect(
        analytics.of(AnalyticsEvents.rraItemFailed).map((p) => p['attempt']),
        [1, 2],
      );
    });

    test('999 on the stock-in leaves it itemSaved, its SAR stored before '
        'the call', () async {
      tax.ioReplies
        ..clear()
        ..add(noReply());
      await expectLater(
        save(_goods()),
        throwsA(isA<RraNotAnsweringException>()),
      );
      expect(store.state('v1'), RraRegState.itemSaved);
      expect(store.sarNo('v1'), 101);
      expect(store.openingQty('v1'), 10);
      expect(
        order.indexOf('write:rraSarNo'),
        lessThan(order.indexOf('io:06:101')),
      );
      expect(tax.masterCount, 0);
      expect(timers, hasLength(1));
      expect(
        analytics.of(AnalyticsEvents.rraItemFailed).single['stage'],
        'saveStockItems',
      );
    });

    test(
      'the 60 s resume sends only the stock steps: the unanswered '
      'stock-in again under its own SAR, with the opening quantity',
      () async {
        tax.ioReplies
          ..clear()
          ..add(noReply())
          ..add(ok());
        await expectLater(
          save(_goods()),
          throwsA(isA<RraNotAnsweringException>()),
        );
        // Two sold while RRA was silent.
        variants['v1'] = _goods(stock: 8);
        stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 8);
        rraDefaultDeps = deps;

        timers.single.$2();
        await pumpEventQueue();

        expect(tax.itemCount, 1);
        expect(tax.ioCount, 2);
        // RRA may have the first one: same SAR, so it can tell.
        expect(tax.ioCalls.last['sarNo'], '101');
        expect(order.where((e) => e.startsWith('sar:')), ['sar:101']);
        expect(tax.ioCalls.last['qty'], 10);
        expect(tax.ioCalls.last['totalAmount'], 1500);
        expect(tax.masterCalls.single['stockMasterQty'], 8);
        expect(store.state('v1'), RraRegState.done);
        expect(store.sarNo('v1'), 101);
        expect(store.stockIn('v1'), RraStockIn.accepted);
        final resumed = analytics.of(AnalyticsEvents.rraItemResumed).single;
        expect(resumed['trigger'], 'retry_60s');
        expect(resumed['attempt'], 2);
        expect(resumed['variant_id'], 'v1');
        expect(resumed.keys, isNot(contains('name')));
      },
    );

    test('a stock-in RRA accepted is never sent again: a failed master '
        'resumes with the master only', () async {
      tax.masterReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'Invalid'))
        ..add(ok());
      await expectLater(
        save(_goods()),
        throwsA(isA<RraRegistrationException>()),
      );
      expect(store.stockIn('v1'), RraStockIn.accepted);
      expect(store.state('v1'), RraRegState.itemSaved);
      variants['v1'] = _goods(stock: 9);
      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 9);

      expect(await resume('v1'), RraResumeOutcome.done);
      expect(await resume('v1'), RraResumeOutcome.skipped);
      expect(tax.ioCount, 1);
      expect(order.where((e) => e.startsWith('sar:')), ['sar:101']);
      expect(tax.masterCalls.map((c) => c['stockMasterQty']), [10, 9]);
      expect(store.state('v1'), RraRegState.done);
    });

    for (final (what, reply) in <(String, Object Function())>[
      (
        'refused with a code',
        () => RwApiResponse(resultCd: '910', resultMsg: 'Invalid'),
      ),
      ('refused by the server', () => RequestRefusedException('400')),
      ('never sent', () => RequestNotSentException('Connection refused')),
    ]) {
      test('a stock-in $what takes a new SAR next time', () async {
        tax.ioReplies
          ..clear()
          ..add(reply())
          ..add(ok());
        await expectLater(save(_goods()), throwsA(anything));
        expect(store.stockIn('v1'), RraStockIn.failed);
        variants['v1'] = _goods();

        expect(await resume('v1'), RraResumeOutcome.done);
        expect(tax.ioCalls.map((c) => c['sarNo']), ['101', '102']);
        expect(store.stockIn('v1'), RraStockIn.accepted);
      });
    }

    test('the 60 s resume skips a variant that was deleted', () async {
      tax.itemReplies
        ..clear()
        ..add(noReply());
      await expectLater(
        save(_goods()),
        throwsA(isA<RraNotAnsweringException>()),
      );
      rraDefaultDeps = deps;
      timers.single.$2();
      await pumpEventQueue();
      expect(tax.itemCount, 1);
      expect(await resume('v1'), RraResumeOutcome.skipped);
    });

    test('a new resume replaces the one already due', () {
      scheduleRraResume('v1', 'b1');
      scheduleRraResume('v1', 'b1');
      expect(timers, hasLength(2));
      expect(timers.first.$3.cancelled, isTrue);
      expect(timers.last.$3.cancelled, isFalse);
    });

    test('nothing is scheduled in local mode', () {
      LocalMode.debugSet(true);
      scheduleRraResume('v1', 'b1');
      expect(timers, isEmpty);
    });
  });

  group('a tracked save', () {
    test('records each step around the calls, then done', () async {
      final v = _goods();
      await save(v);
      expect(order, [
        'write:rraLeaseBy',
        'write:rraLeaseUntil',
        'write:rraRegState',
        'write:rraOpeningQty',
        'item:v1',
        'write:rraRegState',
        'write:stockSynchronized',
        'sar:101',
        'write:rraSarNo',
        'write:rraStockIn',
        'io:06:101',
        'write:rraStockIn',
        'master:v1',
        'write:rraRegState',
        'write:ebmSynced',
        'write:stockSynchronized',
      ]);
      expect(tax.ioCalls.single['qty'], 10);
      expect(tax.ioCalls.single['invoiceNumber'], 101);
      expect(tax.masterCalls.single['stockMasterQty'], 10);
      expect(store.state('v1'), RraRegState.done);
      expect(v.ebmSynced, isTrue);
      expect(v.rraRegState, RraRegState.done);
      expect(v.rraSarNo, 101);
      expect(timers, isEmpty);
      final registered = analytics.of(AnalyticsEvents.rraItemRegistered).single;
      expect(registered['operation'], 'create');
    });

    test('a re-save of an itemSaved item resends saveItems, then the stock '
        'steps with the opening quantity', () async {
      store.seed('v1', {
        'rraRegState': RraRegState.itemSaved,
        'rraOpeningQty': 10.0,
        'rraSarNo': 55,
        'stockSynchronized': false,
        'itemCd': 'RW2CTBJ0000002',
      });
      await save(_goods(stock: 8));
      expect(tax.itemCount, 1);
      expect(order, isNot(contains('write:rraOpeningQty')));
      expect(tax.ioCalls.single['sarNo'], '101');
      expect(tax.ioCalls.single['qty'], 10);
      expect(tax.masterCalls.single['stockMasterQty'], 8);
      expect(store.state('v1'), RraRegState.done);
      expect(
        analytics.of(AnalyticsEvents.rraItemRegistered).single['operation'],
        'resume',
      );
    });

    test('a re-save of a legacy half-registered item resends saveItems and '
        'only the stock master: no second stock-in', () async {
      store.seed('v1', {
        'stockSynchronized': false,
        'itemCd': 'RW2CTBJ0000002',
      });
      final v = _goods(stock: 8)..itemCd = '';
      await save(v);
      expect(v.itemCd, 'RW2CTBJ0000002');
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 0);
      expect(order, isNot(contains('write:rraSarNo')));
      expect(tax.masterCalls.single['stockMasterQty'], 8);
      expect(store.state('v1'), RraRegState.done);
    });

    test('a legacy item whose master fails after the re-save stays legacy: '
        'the retry sends the master only, never an opening stock-in', () async {
      store.seed('v1', {
        'stockSynchronized': false,
        'itemCd': 'RW2CTBJ0000002',
      });
      tax.masterReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'Invalid'))
        ..add(ok());
      final v = _goods(stock: 8);
      await expectLater(save(v), throwsA(isA<RraRegistrationException>()));
      expect(store.state('v1'), isNull);
      expect(v.rraRegState, isNull);
      expect((await store.read('v1'))!.legacyHalfRegistered, isTrue);

      variants['v1'] = _goods(stock: 7);
      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 7);
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.ioCount, 0);
      expect(order, isNot(contains('write:rraSarNo')));
      expect(tax.masterCalls.map((c) => c['stockMasterQty']), [8, 7]);
      expect(store.state('v1'), RraRegState.done);
    });

    test('a pending re-save sends saveItems again with today\'s opening '
        'quantity', () async {
      store.seed('v1', {'rraRegState': 'pending', 'rraOpeningQty': 10.0});
      await save(_goods(stock: 7));
      expect(tax.itemCount, 1);
      expect(store.openingQty('v1'), 7);
      expect(tax.ioCalls.single['qty'], 7);
      expect(store.state('v1'), RraRegState.done);
    });

    test('done or ebmSynced: nothing is sent', () async {
      for (final doc in [
        {'rraRegState': RraRegState.done},
        {'ebmSynced': true},
      ]) {
        store.seed('v1', doc);
        final v = _goods();
        await save(v);
        expect(v.ebmSynced, isTrue);
      }
      expect(order, isEmpty);
      final skipped = analytics.of(AnalyticsEvents.rraItemSkipped);
      expect(skipped.map((p) => p['reason']), [
        'already_registered',
        'already_registered',
      ]);
    });

    test('a new service is done after saveItems', () async {
      await save(_service());
      expect(tax.itemCount, 1);
      expect(tax.ioCount + tax.masterCount, 0);
      expect(store.state('v1'), RraRegState.done);
    });

    test(
      'Pay (itemOnly) stops after saveItems with the pre-sale level',
      () async {
        await save(
          _goods(),
          trigger: 'pay',
          itemOnly: true,
          openingQtyOverride: 4,
        );
        expect(tax.itemCount, 1);
        expect(tax.ioCount, 0);
        expect(store.state('v1'), RraRegState.itemSaved);
        expect(store.openingQty('v1'), 4);
        expect(analytics.of(AnalyticsEvents.rraItemRegistered), isEmpty);
        expect(analytics.of(AnalyticsEvents.rraItemResumed), isEmpty);
      },
    );

    test('parallel variants never share a SAR', () async {
      await Future.wait([save(_goods(id: 'a')), save(_goods(id: 'b'))]);
      expect(tax.ioCalls.map((c) => c['sarNo']).toSet(), {'101', '102'});
    });

    test('a SAR read before the last write reached Ditto is never handed '
        'out twice', () async {
      // The allocator's Ditto write lags: every read still sees 500.
      rraSarAllocator = ({required repository, required branchId, ditto}) =>
          Future.value(Sar(id: 'sar_b1', sarNo: 501, branchId: branchId));
      when(
        () => repo.upsert<Sar>(any()),
      ).thenAnswer((i) async => i.positionalArguments.first as Sar);
      await Future.wait([
        save(_goods(id: 'a')),
        save(_goods(id: 'b')),
        save(_goods(id: 'c')),
      ]);
      expect(tax.ioCalls.map((c) => c['sarNo']), ['501', '502', '503']);
      final bumped = verify(
        () => repo.upsert<Sar>(captureAny()),
      ).captured.cast<Sar>();
      expect(bumped.map((s) => (s.id, s.sarNo)), [
        ('sar_b1', 502),
        ('sar_b1', 503),
      ]);
    });
  });

  group('one registration per variant at a time', () {
    test('save and a background resume at once: one saveItems, one '
        'stock-in', () async {
      variants['v1'] = _goods();
      final saving = save(_goods());
      final resumed = resume('v1');
      expect(rraVariantBusy('v1'), isTrue);
      await saving;
      expect(await resumed, RraResumeOutcome.skipped);
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 1);
      expect(rraVariantBusy('v1'), isFalse);
    });

    test('two saves at once: the second waits and finds it done', () async {
      await Future.wait([save(_goods()), save(_goods()), save(_goods())]);
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 1);
      expect(
        analytics.of(AnalyticsEvents.rraItemSkipped).map((p) => p['reason']),
        ['already_registered', 'already_registered'],
      );
    });

    test('Pay pre-register and after-sale at once: after-sale skips', () async {
      variants['v1'] = _goods();
      final paying = save(_goods(), trigger: 'pay', itemOnly: true);
      final afterSale = resumeRraRegistrationsAfterSale(
        ['v1'],
        branchId: 'b1',
        deps: deps(),
      );
      await Future.wait([paying, afterSale]);
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 0);
    });

    test('a failing body releases the lock', () async {
      await expectLater(
        withRraVariantLock<void>('v1', () async => throw StateError('x')),
        throwsStateError,
      );
      expect(rraVariantBusy('v1'), isFalse);
    });
  });

  group('resumeRraRegistration', () {
    test(
      'after a sale: each half-registered item once, stock steps only',
      () async {
        store.seed('v1', {
          'rraRegState': RraRegState.itemSaved,
          'rraOpeningQty': 10.0,
        });
        variants['v1'] = _goods(stock: 8);
        await resumeRraRegistrationsAfterSale(
          ['v1', 'v1'],
          branchId: 'b1',
          deps: deps(),
        );
        expect(tax.itemCount, 0);
        expect(tax.ioCount, 1);
        expect(tax.ioCalls.single['qty'], 10);
        expect(store.state('v1'), RraRegState.done);
        expect(
          analytics.of(AnalyticsEvents.rraItemResumed).single['trigger'],
          'after_sale',
        );
      },
    );

    test('a pending item finished in the background sends the stock on hand '
        'when the master goes, not what it read at the start', () async {
      store.seed('v1', {'rraRegState': RraRegState.pending});
      variants['v1'] = _goods(stock: 10);
      // Two sold while its stock-in was on its way.
      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 8);
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.itemCount, 1);
      expect(tax.ioCalls.single['qty'], 10);
      expect(tax.masterCalls.single['stockMasterQty'], 8);
      expect(tax.masterCalls.single['approvedQty'], 8);
    });

    test('a variant loaded without its stock still gets a real master: the '
        'quantity goes as approvedQty, so RWTax sends it', () async {
      store.seed('v1', {
        'rraRegState': RraRegState.itemSaved,
        'rraStockIn': RraStockIn.accepted,
      });
      variants['v1'] = _goods()..stock = null;
      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 6);
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.masterCalls.single['approvedQty'], 6);
      expect(tax.masterCalls.single['stockMasterQty'], 6);
      expect(store.state('v1'), RraRegState.done);
    });

    test('with its stock document not on this till yet, no master is sent '
        'and the item stays resumable, not done', () async {
      store.seed('v1', {
        'rraRegState': RraRegState.itemSaved,
        'rraStockIn': RraStockIn.accepted,
      });
      variants['v1'] = _goods()..stock = null;
      expect(await resume('v1'), RraResumeOutcome.skipped);
      expect(tax.masterCount, 0);
      expect(store.state('v1'), RraRegState.itemSaved);
      expect(analytics.of(AnalyticsEvents.rraItemResumed), isEmpty);

      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 4);
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.masterCalls.single['stockMasterQty'], 4);
    });

    test(
      'a variant with no stock record has nothing on hand: master 0',
      () async {
        store.seed('v1', {
          'rraRegState': RraRegState.itemSaved,
          'rraStockIn': RraStockIn.accepted,
        });
        variants['v1'] = _goods()
          ..stock = null
          ..stockId = null;
        expect(await resume('v1'), RraResumeOutcome.done);
        expect(tax.masterCalls.single['approvedQty'], 0);
        expect(store.state('v1'), RraRegState.done);
      },
    );

    test('a legacy half-registered item in the background (or one made '
        'by the Products API, which looks the same) gets only today\'s '
        'stock master', () async {
      store.seed('v1', {
        'stockSynchronized': false,
        'itemCd': 'RW2CTBJ0000002',
      });
      variants['v1'] = _goods(stock: 50);
      stocks['s-v1'] = Stock(id: 's-v1', branchId: 'b1', currentStock: 48);
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.itemCount, 0);
      expect(tax.ioCount, 0);
      expect(tax.masterCalls.single['stockMasterQty'], 48);
      expect(store.state('v1'), RraRegState.done);
    });

    test('a background run writes only what registration changed, never '
        'the whole variant it read back', () async {
      store.seed('v1', {'rraRegState': RraRegState.itemSaved});
      // Read back with the wrong branch ID and no TIN.
      variants['v1'] = _goods()
        ..tin = null
        ..bhfId = '00';
      expect(await resume('v1'), RraResumeOutcome.done);
      verifyNever(() => repo.upsert<Variant>(any()));
      expect(store.docs['v1']!['tin'], 122010961);
      expect(store.docs['v1']!['bhfId'], '04');
      expect(store.state('v1'), RraRegState.done);
      expect(
        store.writes.where((w) => w.$2.containsKey('tin')),
        hasLength(1),
        reason: 'once is enough',
      );
    });

    test(
      'a background run with the right identity writes no identity',
      () async {
        store.seed('v1', {'rraRegState': RraRegState.itemSaved});
        variants['v1'] = _goods()
          ..tin = 122010961
          ..bhfId = '04';
        expect(await resume('v1'), RraResumeOutcome.done);
        verifyNever(() => repo.upsert<Variant>(any()));
        expect(store.writes.where((w) => w.$2.containsKey('tin')), isEmpty);
      },
    );

    test(
      'a pending item in the background gets the whole registration',
      () async {
        store.seed('v1', {'rraRegState': RraRegState.pending});
        variants['v1'] = _goods(stock: 6);
        expect(await resume('v1'), RraResumeOutcome.done);
        expect(tax.itemCount, 1);
        expect(tax.ioCalls.single['qty'], 6);
      },
    );

    test('a half-registered service is just marked done', () async {
      store.seed('v1', {'rraRegState': RraRegState.itemSaved});
      variants['v1'] = _service();
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.itemCount + tax.ioCount + tax.masterCount, 0);
      expect(
        store.docs['v1']!
          ..remove('rraLeaseBy')
          ..remove('rraLeaseUntil'),
        {
          'rraRegState': RraRegState.done,
          'ebmSynced': true,
          'stockSynchronized': true,
          'tin': 122010961,
          'bhfId': '04',
        },
      );
    });

    test('a legacy variant with no state is never re-registered', () async {
      variants['v1'] = _goods();
      // No document at all, a registered legacy item (stockSynchronized
      // true or never set), and one RRA already has in full.
      for (final doc in <Map<String, Object?>?>[
        null,
        {'stockSynchronized': true, 'itemCd': 'RW2CTBJ0000002'},
        {'itemCd': 'RW2CTBJ0000002'},
        {'ebmSynced': true, 'stockSynchronized': false, 'itemCd': 'X'},
      ]) {
        store.docs.remove('v1');
        if (doc != null) store.seed('v1', doc);
        expect(await resume('v1'), RraResumeOutcome.skipped);
      }
      expect(order, isEmpty);
      expect(store.writes, isEmpty);
    });

    test('skips a variant of another branch, an EBM-off branch and one with '
        'no tax server', () async {
      store.seed('v1', {'rraRegState': RraRegState.itemSaved});
      variants['v1'] = _goods(branchId: 'b2');
      expect(await resume('v1'), RraResumeOutcome.skipped);

      variants['v1'] = _goods();
      expect(
        await resume('v1', with_: deps(supports: (_) async => false)),
        RraResumeOutcome.skipped,
      );
      expect(
        await resume('v1', with_: deps(loadEbm: (_) async => null)),
        RraResumeOutcome.skipped,
      );
      final noUrl = Ebm(
        bhfId: '04',
        tinNumber: 1,
        dvcSrlNo: '1',
        businessId: 'biz',
        branchId: 'b1',
        mrc: '',
        taxServerUrl: ' ',
        ebmEnabled: true,
      );
      expect(
        await resume('v1', with_: deps(loadEbm: (_) async => noUrl)),
        RraResumeOutcome.skipped,
      );
      expect(order, isEmpty);
    });

    test('EBM switched off stops a resume even while the cached answer '
        'still says the branch files', () async {
      store.seed('v1', {'rraRegState': RraRegState.itemSaved});
      variants['v1'] = _goods();
      final off = Ebm(
        bhfId: '04',
        tinNumber: 122010961,
        dvcSrlNo: '1',
        businessId: 'biz',
        branchId: 'b1',
        mrc: '',
        taxServerUrl: 'http://vsdc/',
        ebmEnabled: false,
        vatEnabled: true,
      );
      expect(
        await resume(
          'v1',
          with_: deps(supports: (_) async => true, loadEbm: (_) async => off),
        ),
        RraResumeOutcome.skipped,
      );
      expect(order, isEmpty);
    });

    test('does nothing in local mode', () async {
      LocalMode.debugSet(true);
      store.seed('v1', {'rraRegState': RraRegState.itemSaved});
      variants['v1'] = _goods();
      expect(await resume('v1'), RraResumeOutcome.skipped);
      expect(order, isEmpty);
    });

    test('reports not answering and failures without throwing or '
        'scheduling', () async {
      store.seed('v1', {
        'rraRegState': RraRegState.itemSaved,
        'rraOpeningQty': 3.0,
      });
      variants['v1'] = _goods();
      tax.ioReplies
        ..clear()
        ..add(noReply());
      expect(await resume('v1'), RraResumeOutcome.notAnswering);
      tax.ioReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'bad'));
      expect(await resume('v1'), RraResumeOutcome.failed);
      expect(timers, isEmpty);
      final failed = analytics.of(AnalyticsEvents.rraItemFailed);
      expect(failed.map((p) => p['trigger']), ['sweep', 'sweep']);
      expect(failed.map((p) => p['attempt']), [1, 2]);
    });
  });

  group('checkpoints a retry depends on', () {
    late _FaultyStore faulty;
    setUp(() {
      faulty = _FaultyStore(order);
      store = faulty;
    });

    test('a checkpoint that cannot be read is not a new registration: '
        'nothing is sent', () async {
      faulty.seed('v1', {
        'rraRegState': RraRegState.itemSaved,
        'rraStockIn': RraStockIn.accepted,
      });
      faulty.failReads = true;
      await expectLater(save(_goods()), throwsA(isA<RraCheckpointException>()));
      variants['v1'] = _goods();
      expect(await resume('v1'), RraResumeOutcome.failed);
      expect(tax.itemCount + tax.ioCount + tax.masterCount, 0);
      expect(faulty.writes, isEmpty);
    });

    test('pending not stored: saveItems is never sent', () async {
      faulty.failKeys.add('rraRegState:${RraRegState.pending}');
      await expectLater(save(_goods()), throwsA(isA<RraCheckpointException>()));
      expect(tax.itemCount, 0);
      expect(timers, isEmpty);
      expect(
        analytics.of(AnalyticsEvents.rraItemFailed).single['stage'],
        'saveItems',
      );
    });

    test('itemSaved not stored: Pay does not go on to the sale', () async {
      faulty.failKeys.add('rraRegState:${RraRegState.itemSaved}');
      await expectLater(
        save(_goods(), trigger: 'pay', itemOnly: true, openingQtyOverride: 4),
        throwsA(isA<RraCheckpointException>()),
      );
      expect(tax.itemCount, 1);
      expect(faulty.state('v1'), RraRegState.pending);
      expect(faulty.openingQty('v1'), 4);
    });

    test('the stock-in\'s SAR not stored: the 06 is never sent', () async {
      faulty.failKeys.add('rraSarNo');
      await expectLater(save(_goods()), throwsA(isA<RraCheckpointException>()));
      expect(tax.ioCount, 0);
      expect(tax.masterCount, 0);
      expect(faulty.state('v1'), RraRegState.itemSaved);
      expect(faulty.stockIn('v1'), isNull);
    });

    test('a lost lease, answer, identity or done costs only a repeat: the '
        'registration still finishes', () async {
      faulty.failKeys.addAll({
        'rraLeaseBy',
        'rraStockIn:${RraStockIn.accepted}',
        'rraRegState:${RraRegState.done}',
      });
      final v = _goods();
      await save(v);
      expect(tax.itemCount, 1);
      expect(tax.ioCount, 1);
      expect(tax.masterCount, 1);
      expect(v.rraRegState, RraRegState.done);
      expect(faulty.stockIn('v1'), RraStockIn.sending);
      expect(faulty.state('v1'), RraRegState.itemSaved);
      expect(order.where((e) => e.startsWith('write-failed:')), hasLength(3));

      // A background run whose claim is not stored keeps off.
      faulty.failKeys
        ..clear()
        ..add('rraLeaseBy');
      variants['v1'] = _goods()..bhfId = '00';
      expect(await resume('v1'), RraResumeOutcome.skipped);
      expect(tax.ioCount, 1);

      // The retry resends the stock-in under the same SAR.
      faulty.failKeys
        ..clear()
        ..add('tin');
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(tax.ioCalls.map((c) => c['sarNo']), ['101', '101']);
      expect(faulty.state('v1'), RraRegState.done);
      expect(order, contains('write-failed:tin'));
    });

    test('a refused stock-in whose failure cannot be stored still reports '
        'the refusal', () async {
      faulty.failKeys.add('rraStockIn:${RraStockIn.failed}');
      tax.ioReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'Invalid'));
      await expectLater(
        save(_goods()),
        throwsA(isA<RraRegistrationException>()),
      );
      expect(faulty.stockIn('v1'), RraStockIn.sending);
    });
  });

  group('one till at a time', () {
    final now = DateTime.utc(2027, 1, 2, 9);
    setUp(() {
      rraNow = () => now;
      rraLeaseOwner = 'this-till';
    });

    Map<String, Object?> leased(String by, Duration left) => {
      'rraRegState': RraRegState.itemSaved,
      'rraOpeningQty': 10.0,
      'rraLeaseBy': by,
      'rraLeaseUntil': now.add(left).toIso8601String(),
    };

    test(
      'a background run leaves a variant another till is finishing',
      () async {
        store.seed('v1', leased('other-till', const Duration(minutes: 3)));
        variants['v1'] = _goods();
        for (final trigger in ['sweep', 'after_sale', 'retry_60s']) {
          expect(
            await resume('v1', trigger: trigger),
            RraResumeOutcome.skipped,
          );
        }
        expect(order, isEmpty);
      },
    );

    test('a lease that ran out, or this till\'s own, is taken', () async {
      store.seed('v1', leased('other-till', const Duration(seconds: -1)));
      store.seed('v2', leased('this-till', const Duration(minutes: 3)));
      variants['v1'] = _goods();
      variants['v2'] = _goods(id: 'v2');
      expect(await resume('v1'), RraResumeOutcome.done);
      expect(await resume('v2'), RraResumeOutcome.done);
      expect(store.docs['v1']!['rraLeaseBy'], 'this-till');
      expect(
        store.docs['v1']!['rraLeaseUntil'],
        now.add(rraLeaseLength).toIso8601String(),
      );
      expect(tax.ioCount, 2);
    });

    test('two tills claiming at once: only the one whose claim stands '
        'after the wait sends anything', () async {
      rraLeaseSettle = const Duration(milliseconds: 1);
      final racing = _RacingStore(order)
        ..seed('v1', {'rraRegState': RraRegState.itemSaved});
      variants['v1'] = _goods();
      final outcome = await resumeRraRegistration(
        'v1',
        branchId: 'b1',
        trigger: 'sweep',
        deps: RraRegisterDeps(
          tax: tax,
          repository: repo,
          store: racing,
          loadEbm: (_) async => _ebm,
          getVariant: (id) async => variants[id],
          getStock: (id) async => stocks[id],
          currentBranchId: () => 'b1',
          supports: (_) async => true,
        ),
      );
      expect(outcome, RraResumeOutcome.skipped);
      expect(racing.reads, 2, reason: 'read again after the wait');
      expect(tax.itemCount + tax.ioCount + tax.masterCount, 0);
    });

    test('a save takes the lease before sending', () async {
      await save(_goods());
      expect(order.take(3), [
        'write:rraLeaseBy',
        'write:rraLeaseUntil',
        'write:rraRegState',
      ]);
      expect(store.docs['v1']!['rraLeaseBy'], 'this-till');
    });

    test('a save while another till finishes it sends saveItems only and '
        'leaves it the stock steps', () async {
      store.seed('v1', leased('other-till', const Duration(minutes: 3)));
      final v = _goods();
      await save(v);
      expect(tax.itemCount, 1);
      expect(tax.ioCount + tax.masterCount, 0);
      expect(store.docs['v1']!['rraLeaseBy'], 'other-till');
      expect(store.state('v1'), RraRegState.itemSaved);
      expect(analytics.of(AnalyticsEvents.rraItemRegistered), isEmpty);
    });
  });

  group('untracked (hotel rooms) is unchanged', () {
    test('a 999 reply: no state, no resume, same text, and the room still '
        'rolls back', () async {
      tax.itemReplies
        ..clear()
        ..add(noReply());
      final caught = await save(
        _service(),
        track: false,
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(caught, isA<RraNotAnsweringException>());
      expect(
        caught.toString(),
        'Exception: RRA saveItems failed for 107: '
        'No answer from the tax server (empty reply) (999)',
      );
      expect(hotelRraRejectedRegistration(caught!), isTrue);
      expect(tax.itemCount, 1);
      expect(store.writes, isEmpty);
      expect(store.reads, 0);
      expect(timers, isEmpty);
      final failed = analytics.of(AnalyticsEvents.rraItemFailed).single;
      expect(failed.containsKey('trigger'), isFalse);
      expect(failed.containsKey('attempt'), isFalse);
    });

    test(
      'goods: the whole sequence through the branch SAR, as before',
      () async {
        resetRraRegisterState();
        rraResumeTimer = (d, cb) => fail('no resume is scheduled');
        when(
          () => repo.upsert<Sar>(any()),
        ).thenAnswer((i) async => i.positionalArguments.first as Sar);
        final v = _goods();
        await save(v, track: false);
        expect(order, ['item:v1', 'io:06:1', 'master:v1']);
        expect(tax.ioCalls.single['qty'], 10);
        expect(v.ebmSynced, isTrue);
        expect(v.rraRegState, isNull);
        expect(store.writes, isEmpty);
        expect(
          analytics.of(AnalyticsEvents.rraItemRegistered).single['operation'],
          'create',
        );
      },
    );

    test('a refused stock step stays a rejection', () async {
      tax.ioReplies
        ..clear()
        ..add(RwApiResponse(resultCd: '910', resultMsg: 'bad'));
      final v = _goods()..stockSynchronized = false;
      final caught = await save(
        v,
        track: false,
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(caught, isA<RraRegistrationException>());
      expect(caught, isNot(isA<RraNotAnsweringException>()));
      // saveItems had passed before: resumed, not re-sent.
      expect(tax.itemCount, 0);
      expect(
        analytics.of(AnalyticsEvents.rraItemFailed).single['operation'],
        'resume',
      );
    });
  });

  group('RraRegisterDeps.fromServices', () {
    test('reads through the capella strategy and the box', () async {
      final strategy = _MockSyncStrategy();
      final db = _MockDb();
      final box = _MockBox();
      services_locator.getIt
        ..registerSingleton<TaxApi>(tax)
        ..registerSingleton<LocalStorage>(box)
        ..registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
      when(() => strategy.getStrategy(any())).thenReturn(db);
      when(
        () => db.ebm(branchId: 'b1', fetchRemote: false),
      ).thenAnswer((_) async => _ebm);
      when(() => db.getVariant(id: 'v1')).thenAnswer((_) async => _goods());
      final stock = Stock(id: 's1', branchId: 'b1', currentStock: 2);
      when(() => db.getStockById(id: 's1')).thenAnswer((_) async => stock);
      when(() => box.getBranchId()).thenReturn('b1');

      final d = RraRegisterDeps.fromServices(repository: repo);
      expect(d.tax, same(tax));
      expect(d.repository, same(repo));
      expect(d.ditto, isNull);
      expect(d.store, isA<DittoRraRegStateStore>());
      expect(await d.loadEbm('b1'), same(_ebm));
      expect((await d.getVariant('v1'))?.id, 'v1');
      expect(await d.getStock('s1'), same(stock));
      expect(d.currentBranchId(), 'b1');
      // The default capability check answers no for a blank branch at once.
      expect(await d.supports(''), isFalse);
      verify(() => strategy.getStrategy(Strategy.capella)).called(3);
      // Without a repository it takes the app's, which tests never set up.
      expect(RraRegisterDeps.fromServices, throwsStateError);
    });
  });
}
