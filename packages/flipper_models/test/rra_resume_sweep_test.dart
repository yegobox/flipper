import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flipper_models/sync/utils/rra_resume_sweep.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/repository.dart';

import 'support/memory_rra_reg_store.dart';
import 'support/recording_tax_api.dart';

// flutter test --no-pub test/rra_resume_sweep_test.dart
//
// The background sweep finishes RRA registrations that stopped half way,
// one item at a time, 30 s after first paint and every 15 min.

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

/// [MemoryRraRegStore] that also answers the candidates query, and counts it.
class _SweepStore extends MemoryRraRegStore {
  _SweepStore(super.order);

  final List<({Variant variant, RraRegSnapshot snap})> found = [];
  int candidateCalls = 0;
  DateTime? cutoff;
  int? limit;
  Completer<void>? gate;
  Object? failWith;

  @override
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  }) async {
    candidateCalls++;
    cutoff = legacyCutoff;
    this.limit = limit;
    final g = gate;
    if (g != null) await g.future;
    final error = failWith;
    if (error != null) throw error;
    return found;
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this.callback);
  final Duration duration;
  final Function callback;
  bool cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled;
  @override
  int get tick => 0;
}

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

Variant _goods(String id, {double stock = 8, String itemTyCd = '2'}) => Variant(
  id: id,
  name: 'Juice $id',
  branchId: 'b1',
  itemCd: 'RW2CTBJ-$id',
  itemClsCd: '5020230602',
  itemNm: 'Juice',
  itemTyCd: itemTyCd,
  taxTyCd: 'B',
  supplyPrice: 100,
  retailPrice: 150,
  stockId: 's-$id',
  stock: Stock(id: 's-$id', branchId: 'b1', currentStock: stock),
);

RwApiResponse _rejected() => RwApiResponse(resultCd: '910', resultMsg: 'no');

void main() {
  late List<String> order;
  late RecordingTaxApi tax;
  late _SweepStore store;
  late _FakeRepo repo;
  late _FakeAnalytics analytics;
  late Map<String, Variant> variants;
  late Map<String, Stock> stocks;
  late List<String> perfLabels;
  late int supportsCalls;
  late bool ebmOn;
  late String? Function() branch;
  late int sarCounter;

  setUpAll(() {
    registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
  });

  setUp(() async {
    await services_locator.getIt.reset();
    resetRraRegisterState();
    // Background runs claim a variant, then wait for other tills' claims.
    rraLeaseSettle = Duration.zero;
    RraResumeSweepSchedule.reset();
    LocalMode.debugSet(false);
    order = [];
    tax = RecordingTaxApi(order);
    store = _SweepStore(order);
    repo = _FakeRepo();
    analytics = _FakeAnalytics();
    services_locator.getIt.registerSingleton<ProductAnalytics>(analytics);
    when(
      () => repo.upsert<Variant>(any()),
    ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    sarCounter = 100;
    rraSarAllocator = ({required repository, required branchId, ditto}) async =>
        Sar(sarNo: ++sarCounter, branchId: branchId);
    variants = {};
    stocks = {};
    perfLabels = [];
    PerfTrack.track = <T>(String label, Future<T> Function() body) {
      perfLabels.add(label);
      return body();
    };
    supportsCalls = 0;
    ebmOn = true;
    branch = () => 'b1';
  });

  tearDown(() async {
    resetRraRegisterState();
    RraResumeSweepSchedule.reset();
    LocalMode.debugSet(false);
    PerfTrack.track = PerfTrack.untracked;
    await services_locator.getIt.reset();
  });

  RraRegisterDeps deps() => RraRegisterDeps(
    tax: tax,
    repository: repo,
    store: store,
    loadEbm: (_) async => _ebm,
    getVariant: (id) async => variants[id],
    getStock: (id) async => stocks[id],
    currentBranchId: () => branch(),
    supports: (_) async {
      supportsCalls++;
      return ebmOn;
    },
  );

  /// Adds a stuck item: on the branch, in the store and in the candidates.
  void stuck(
    String id, {
    String? state = RraRegState.itemSaved,
    double? openingQty = 10,
    double stock = 8,
    bool? stockSynchronized,
    String itemTyCd = '2',
  }) {
    final v = _goods(id, stock: stock, itemTyCd: itemTyCd);
    variants[id] = v;
    stocks['s-$id'] = Stock(id: 's-$id', branchId: 'b1', currentStock: stock);
    final doc = <String, Object?>{
      'rraRegState': ?state,
      'rraOpeningQty': ?openingQty,
      'stockSynchronized': ?stockSynchronized,
      'itemCd': v.itemCd,
    };
    store.seed(id, doc);
    store.found.add((variant: v, snap: RraRegSnapshot.fromDoc({...doc})));
  }

  Future<int> sweep({DateTime? now, int limit = 20}) =>
      resumeHalfRegisteredVariants('b1', deps: deps(), now: now, limit: limit);

  group('nothing to do', () {
    test('local mode: no query, no RRA', () async {
      LocalMode.debugSet(true);
      stuck('a');
      expect(await sweep(), 0);
      expect(store.candidateCalls, 0);
      expect(supportsCalls, 0);
      expect(order, isEmpty);
    });

    test('EBM off: no query, no RRA', () async {
      ebmOn = false;
      stuck('a');
      expect(await sweep(), 0);
      expect(supportsCalls, 1);
      expect(store.candidateCalls, 0);
      expect(order, isEmpty);
    });

    test('no branch: nothing at all', () async {
      expect(await resumeHalfRegisteredVariants('', deps: deps()), 0);
      expect(supportsCalls, 0);
    });

    test('no stuck items: one query, no RRA', () async {
      expect(await sweep(), 0);
      expect(store.candidateCalls, 1);
      expect(order, isEmpty);
    });

    test('a failed query never throws and frees the branch', () async {
      store.failWith = StateError('ditto closed');
      expect(await sweep(), 0);
      store.failWith = null;
      expect(await sweep(), 0);
      expect(store.candidateCalls, 2);
    });
  });

  test('finishes a half-registered item with its opening quantity', () async {
    stuck('a', openingQty: 10, stock: 8); // 2 sold since it was saved
    expect(await sweep(), 1);
    expect(tax.itemCount, 0, reason: 'RRA already has the item');
    expect(tax.ioCalls.single['qty'], 10, reason: 'stored opening, not stock');
    expect(tax.ioCalls.single['sarTyCd'], '06');
    expect(tax.masterCalls.single['stockMasterQty'], 8);
    expect(store.state('a'), RraRegState.done);
    final resumed = analytics.of(AnalyticsEvents.rraItemResumed).single;
    expect(resumed['trigger'], 'sweep');
    expect(resumed['variant_id'], 'a');
  });

  test('a pending item gets the whole registration', () async {
    stuck('a', state: RraRegState.pending, openingQty: 5, stock: 5);
    expect(await sweep(), 1);
    expect(order.where((o) => !o.startsWith('write:')), [
      'item:a',
      'io:06:101',
      'master:a',
    ]);
    expect(store.state('a'), RraRegState.done);
  });

  test('stops at the first item RRA does not answer for', () async {
    stuck('a');
    stuck('b');
    stuck('c');
    tax.ioReplies
      ..clear()
      ..add(noReply());
    expect(await sweep(), 0);
    expect(tax.ioCount, 1);
    expect(store.state('b'), RraRegState.itemSaved);
  });

  test('continues past a rejection', () async {
    stuck('a');
    stuck('b');
    tax.ioReplies
      ..clear()
      ..addAll([_rejected(), ok()]);
    expect(await sweep(), 1);
    expect(tax.ioCount, 2);
    expect(store.state('a'), RraRegState.itemSaved);
    expect(store.state('b'), RraRegState.done);
  });

  test('stops after three rejections in a row', () async {
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      stuck(id);
    }
    tax.ioReplies
      ..clear()
      ..add(_rejected());
    expect(await sweep(), 0);
    expect(tax.ioCount, 3);
  });

  test('a success resets the rejection count', () async {
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      stuck(id);
    }
    tax.ioReplies
      ..clear()
      ..addAll([_rejected(), _rejected(), ok(), _rejected(), _rejected()]);
    expect(await sweep(), 1);
    expect(tax.ioCount, 5);
  });

  test('a finished legacy service resets the rejection count', () async {
    for (final id in ['a', 'svc1', 'b', 'svc2', 'c', 'd']) {
      if (id.startsWith('svc')) {
        stuck(
          id,
          state: null,
          openingQty: null,
          stockSynchronized: false,
          itemTyCd: '3',
        );
      } else {
        stuck(id);
      }
    }
    tax.ioReplies
      ..clear()
      ..addAll([_rejected(), _rejected(), _rejected(), ok()]);
    expect(await sweep(), 3);
    expect(tax.ioCount, 4, reason: 'no three refusals in a row');
    expect(store.state('d'), RraRegState.done);
  });

  test('items RRA keeps refusing never keep the sweep from the rest', () async {
    final t0 = DateTime.utc(2027, 1, 2, 8);
    for (final id in ['bad1', 'bad2', 'bad3', 'good1', 'good2']) {
      stuck(id);
    }
    tax.ioReplies
      ..clear()
      ..addAll([_rejected(), _rejected(), _rejected(), ok()]);
    expect(await sweep(now: t0), 0, reason: 'three refusals in a row');
    expect(tax.ioCount, 3);

    // The next run, 15 min on: the refused three wait, the rest go.
    expect(await sweep(now: t0.add(const Duration(minutes: 15))), 2);
    expect(store.limit, 43, reason: 'room for the three waiting');
    expect(tax.ioCalls.skip(3).map((c) => c['variantId']), ['good1', 'good2']);

    // After 30 min they are tried again; a second refusal waits an hour.
    tax.ioReplies
      ..clear()
      ..addAll([_rejected(), ok()]);
    store.found.removeWhere((c) => c.variant.id.startsWith('good'));
    expect(await sweep(now: t0.add(const Duration(minutes: 31))), 2);
    expect(await sweep(now: t0.add(const Duration(minutes: 62))), 0);
    expect(tax.ioCount, 8, reason: 'bad1 waits its hour; the rest are done');
    expect(await sweep(now: t0.add(const Duration(minutes: 92))), 1);
    expect(store.state('bad1'), RraRegState.done);
  });

  test('the back-off doubles from 30 min up to a day', () {
    expect(rraSweepBackoff(1), const Duration(minutes: 30));
    expect(rraSweepBackoff(2), const Duration(hours: 1));
    expect(rraSweepBackoff(3), const Duration(hours: 2));
    expect(rraSweepBackoff(6), const Duration(hours: 16));
    expect(rraSweepBackoff(7), const Duration(hours: 24));
    expect(rraSweepBackoff(40), const Duration(hours: 24));
  });

  test('at most 20 a run, from one query, timed locally only', () async {
    for (var i = 0; i < 25; i++) {
      stuck('v$i');
    }
    expect(await sweep(), 20);
    expect(tax.ioCount, 20);
    expect(store.candidateCalls, 1);
    expect(store.limit, 40, reason: 'room for rows filtered out in Dart');
    expect(perfLabels, ['rra.resume_sweep']);
  });

  test('never two sweeps of a branch at once', () async {
    stuck('a');
    store.gate = Completer<void>();
    final first = sweep();
    await Future<void>.delayed(Duration.zero);
    expect(await sweep(), 0, reason: 'the first is still running');
    store.gate!.complete();
    expect(await first, 1);
    expect(store.candidateCalls, 1);
    store.gate = null;
    expect(await sweep(), 0, reason: 'free again once it finished');
    expect(store.candidateCalls, 2);
  });

  test('legacy items are looked for only 14 days back', () async {
    final now = DateTime.utc(2027, 1, 1, 12);
    await sweep(now: now);
    expect(store.cutoff, now.subtract(const Duration(days: 14)));
  });

  test('a legacy half-registered item gets only today\'s stock master, '
      'never a second stock-in', () async {
    // A Products API item looks exactly like this and RRA already has its
    // stock-in; an evicted sales history could not rebuild the opening.
    stuck(
      'a',
      state: null,
      openingQty: null,
      stock: 8,
      stockSynchronized: false,
    );
    expect(await sweep(), 1);
    expect(tax.itemCount, 0);
    expect(tax.ioCount, 0);
    expect(tax.masterCalls.single['stockMasterQty'], 8);
    expect(store.state('a'), RraRegState.done);
  });

  test('a never-flagged item is never sent', () async {
    // No state and stock steps done: registered before states existed.
    stuck('a', state: null, openingQty: null, stockSynchronized: true);
    expect(await sweep(), 0);
    expect(order, isEmpty);
    expect(store.state('a'), isNull);
  });

  test('a legacy service is only marked done', () async {
    stuck(
      'svc',
      state: null,
      openingQty: null,
      stockSynchronized: false,
      itemTyCd: '3',
    );
    expect(await sweep(), 1);
    expect(tax.itemCount + tax.ioCount + tax.masterCount, 0);
    expect(store.writes.single.$2, {
      'rraRegState': RraRegState.done,
      'ebmSynced': true,
      'stockSynchronized': true,
    });
    expect(perfLabels, ['rra.resume_sweep', 'rra.resume_sweep.write']);
  });

  test('a legacy service being registered elsewhere is left alone', () async {
    stuck(
      'svc',
      state: null,
      openingQty: null,
      stockSynchronized: false,
      itemTyCd: '3',
    );
    final release = Completer<void>();
    final held = withRraVariantLock<void>('svc', () => release.future);
    expect(await sweep(), 0);
    expect(store.writes, isEmpty);
    release.complete();
    await held;
  });

  group('a legacy service is read again under its lock', () {
    void legacyService(String id) => stuck(
      id,
      state: null,
      openingQty: null,
      stockSynchronized: false,
      itemTyCd: '3',
    );

    test('saved as goods since the query: stock master, no stock-in', () async {
      legacyService('svc');
      // The till saved it as goods after the candidates were read.
      variants['svc'] = _goods('svc');
      expect(await sweep(), 1);
      expect(tax.ioCount, 0, reason: 'legacy: RRA has its stock-in');
      expect(tax.masterCalls.single['stockMasterQty'], 8);
      expect(store.state('svc'), RraRegState.done);
    });

    test('finished elsewhere since the query: nothing written', () async {
      legacyService('svc');
      store.docs['svc']!['rraRegState'] = RraRegState.done;
      expect(await sweep(), 0);
      expect(store.writes, isEmpty);
      expect(order, isEmpty);
    });

    test('gone since the query: nothing written', () async {
      legacyService('svc');
      variants.remove('svc');
      expect(await sweep(), 0);
      expect(store.writes, isEmpty);
      expect(order, isEmpty);
    });
  });

  test('a branch switch stops the sweep', () async {
    stuck('a');
    stuck('b');
    var checks = 0;
    branch = () => ++checks > 1 ? 'b2' : 'b1';
    expect(await sweep(), 1);
    expect(tax.ioCount, 1);
    expect(store.state('b'), RraRegState.itemSaved);
  });

  test('without deps it uses the app wiring', () async {
    rraDefaultDeps = deps;
    stuck('a');
    expect(await resumeHalfRegisteredVariants('b1'), 1);
  });

  group('schedule', () {
    late List<_FakeTimer> timers;
    late List<Timer> kept;
    late List<String> runs;
    late Completer<void> painted;

    setUp(() {
      timers = [];
      kept = [];
      runs = [];
      painted = Completer<void>();
      RraResumeSweepSchedule.waitFirstPaint = () => painted.future;
      RraResumeSweepSchedule.timer = (d, cb) {
        final t = _FakeTimer(d, cb);
        timers.add(t);
        return t;
      };
      RraResumeSweepSchedule.periodic = (d, cb) {
        final t = _FakeTimer(d, cb);
        timers.add(t);
        return t;
      };
      RraResumeSweepSchedule.run = (branchId, _) async {
        runs.add(branchId);
        return 0;
      };
    });

    Future<void> fire(_FakeTimer t) async {
      if (t.duration == RraResumeSweepSchedule.interval) {
        (t.callback as void Function(Timer))(t);
      } else {
        (t.callback as void Function())();
      }
      await Future<void>.delayed(Duration.zero);
    }

    test(
      '30 s after first paint, then every 15 min, once per launch',
      () async {
        RraResumeSweepSchedule.start(keep: kept.add, deps: deps());
        expect(timers.map((t) => t.duration), [const Duration(minutes: 15)]);
        await Future<void>.delayed(Duration.zero);
        expect(timers, hasLength(1), reason: 'nothing before first paint');

        painted.complete();
        await Future<void>.delayed(Duration.zero);
        expect(timers.map((t) => t.duration), [
          const Duration(minutes: 15),
          const Duration(seconds: 30),
        ]);
        expect(kept, timers, reason: 'the owner cancels them');
        expect(runs, isEmpty);

        await fire(timers[1]);
        expect(runs, ['b1']);
        await fire(timers[0]);
        expect(runs, ['b1', 'b1']);

        RraResumeSweepSchedule.start(keep: kept.add, deps: deps());
        await Future<void>.delayed(Duration.zero);
        expect(timers, hasLength(2), reason: 'a second start does nothing');
      },
    );

    test('no branch, local mode or a failed start: no run, no throw', () async {
      RraResumeSweepSchedule.start(keep: kept.add, deps: deps());
      branch = () => null;
      await fire(timers.single);
      branch = () => '';
      await fire(timers.single);
      branch = () => 'b1';
      LocalMode.debugSet(true);
      await fire(timers.single);
      LocalMode.debugSet(false);
      RraResumeSweepSchedule.run = (_, _) async => throw StateError('boom');
      await fire(timers.single);
      expect(runs, isEmpty);
    });

    test('without deps it uses the app wiring', () async {
      rraDefaultDeps = deps;
      RraResumeSweepSchedule.start(keep: kept.add);
      await fire(timers.single);
      expect(runs, ['b1']);
    });

    test('real timers: no run before first paint + 30 s', () {
      RraResumeSweepSchedule.reset();
      fakeAsync((clock) {
        RraResumeSweepSchedule.waitFirstPaint = () =>
            Future<void>.delayed(const Duration(seconds: 2));
        RraResumeSweepSchedule.run = (branchId, _) async {
          runs.add(branchId);
          return 0;
        };
        final owned = <Timer>[];
        RraResumeSweepSchedule.start(keep: owned.add, deps: deps());
        clock.elapse(const Duration(seconds: 31));
        expect(runs, isEmpty);
        clock.elapse(const Duration(seconds: 1));
        expect(runs, ['b1']);
        clock.elapse(const Duration(minutes: 15) - const Duration(seconds: 32));
        expect(runs, ['b1', 'b1']);
        clock.elapse(const Duration(minutes: 15));
        expect(runs, ['b1', 'b1', 'b1']);
        for (final t in owned) {
          t.cancel();
        }
      });
    });

    test('the default run is the sweep', () async {
      RraResumeSweepSchedule.reset();
      RraResumeSweepSchedule.waitFirstPaint = () => painted.future;
      RraResumeSweepSchedule.periodic = (d, cb) {
        final t = _FakeTimer(d, cb);
        timers.add(t);
        return t;
      };
      stuck('a');
      RraResumeSweepSchedule.start(keep: kept.add, deps: deps());
      await fire(timers.single);
      await pumpEventQueue();
      expect(store.state('a'), RraRegState.done);
    });
  });
}
