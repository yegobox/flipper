import 'dart:async';

import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_sale_pre_register.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/repository.dart';

import 'support/memory_rra_reg_store.dart';
import 'support/recording_tax_api.dart';

// flutter test --no-pub test/rra_sale_pre_register_test.dart
//
// POS Pay registers (saveItems only) a cart item whose registration never
// got past `pending`, before the sale names it. A cart without one makes no
// call at all.

class _FakeRepo extends Mock implements Repository {}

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

Variant _goods(String id, {String? state, double? stock}) => Variant(
  id: id,
  name: 'Juice $id',
  branchId: 'b1',
  itemCd: 'RW2CTBJ000000$id',
  itemClsCd: '5020230602',
  itemNm: 'Juice',
  itemTyCd: '2',
  taxTyCd: 'B',
  supplyPrice: 100,
  retailPrice: 150,
  stockId: 's-$id',
  stock: stock == null
      ? null
      : Stock(id: 's-$id', branchId: 'b1', currentStock: stock),
  rraRegState: state,
);

Variant _service(String id, {String? state}) => Variant(
  id: id,
  name: 'Room $id',
  branchId: 'b1',
  itemCd: 'RW2NTBJ000000$id',
  itemClsCd: '90101500',
  itemNm: 'Room',
  itemTyCd: '3',
  taxTyCd: 'B',
  retailPrice: 50000,
  rraRegState: state,
);

void main() {
  late List<String> order;
  late RecordingTaxApi tax;
  late MemoryRraRegStore store;
  late _FakeRepo repo;
  late int ebmLoads;
  late int willSignCalls;
  late Ebm? ebm;
  late Future<void> Function() willSignDelay;
  late Future<void> Function() ebmDelay;

  setUpAll(() {
    registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
  });

  setUp(() async {
    await services_locator.getIt.reset();
    resetRraRegisterState();
    resetPayPreRegister();
    LocalMode.debugSet(false);
    order = [];
    tax = RecordingTaxApi(order);
    store = MemoryRraRegStore(order);
    repo = _FakeRepo();
    when(
      () => repo.upsert<Variant>(any()),
    ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    ebmLoads = 0;
    willSignCalls = 0;
    ebm = _ebm;
    willSignDelay = () async {};
    ebmDelay = () async {};
  });

  tearDown(() async {
    resetRraRegisterState();
    LocalMode.debugSet(false);
    await services_locator.getIt.reset();
  });

  RraRegisterDeps deps() => RraRegisterDeps(
    tax: tax,
    repository: repo,
    store: store,
    loadEbm: (_) async {
      ebmLoads++;
      await ebmDelay();
      return ebm;
    },
    getVariant: (_) async => null,
    getStock: (_) async => null,
    currentBranchId: () => 'b1',
    supports: (_) async => true,
  );

  Future<void> preRegister(
    Iterable<Variant> variants, {
    Map<String, double> levels = const {},
    bool signs = true,
  }) => preRegisterPendingSaleVariants(
    variants: variants,
    preSaleLevels: levels,
    willSign: () async {
      willSignCalls++;
      await willSignDelay();
      return signs;
    },
    deps: deps(),
  );

  void seedPending(Variant v) =>
      store.seed(v.id, {'rraRegState': RraRegState.pending});

  test('a cart of registered items makes no call at all', () async {
    await preRegister([
      _goods('1'),
      _goods('2', state: RraRegState.done),
      _goods('3', state: RraRegState.itemSaved),
      _service('4'),
    ]);
    expect(willSignCalls, 0);
    expect(ebmLoads, 0);
    expect(store.reads, 0);
    expect(order, isEmpty);
  });

  test('a pending item gets saveItems only, with the Pay-time quantity '
      'as its opening', () async {
    final v = _goods('1', state: RraRegState.pending, stock: 3);
    seedPending(v);
    await preRegister([v], levels: {'s-1': 7});
    expect(order, [
      'write:rraRegState',
      'write:rraOpeningQty',
      'item:1',
      'write:rraRegState',
      'write:stockSynchronized',
      // Only what registration changed: the branch's TIN and branch ID.
      'write:tin',
      'write:bhfId',
    ]);
    // Pay's copy came back from Ditto: never rewrite the whole variant.
    verifyNever(() => repo.upsert<Variant>(any()));
    expect(tax.ioCount, 0);
    expect(tax.masterCount, 0);
    expect(store.state('1'), RraRegState.itemSaved);
    expect(store.openingQty('1'), 7);
    expect(v.rraRegState, RraRegState.itemSaved);
  });

  test('with no Pay-time level the opening is the stock it carries', () async {
    final v = _goods('1', state: RraRegState.pending, stock: 4);
    await preRegister([v]);
    expect(store.openingQty('1'), 4);
  });

  test('a pending service is registered and done', () async {
    final v = _service('9', state: RraRegState.pending);
    await preRegister([v]);
    expect(tax.itemCount, 1);
    expect(tax.ioCount, 0);
    expect(store.state('9'), RraRegState.done);
  });

  test('two pending items run one at a time; a repeated copy once', () async {
    final a = _goods('1', state: RraRegState.pending);
    final b = _goods('2', state: RraRegState.pending);
    await preRegister([a, b, a]);
    expect(order.where((o) => o.startsWith('item:')).toList(), [
      'item:1',
      'item:2',
    ]);
    expect(ebmLoads, 1);
  });

  test('an item another run just finished is not sent again', () async {
    final v = _goods('1', state: RraRegState.pending);
    store.seed('1', {'rraRegState': RraRegState.done});
    await preRegister([v]);
    expect(tax.itemCount, 0);
  });

  test(
    'no reply: the error a silent sale gives, and it stays pending',
    () async {
      tax.itemReplies
        ..clear()
        ..add(noReply());
      final v = _goods('1', state: RraRegState.pending);
      Object? thrown;
      try {
        await preRegister([v]);
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<RequestOutcomeUnknownException>());
      expect(
        (thrown as RequestOutcomeUnknownException).message,
        noReply().resultMsg,
      );
      expect(store.state('1'), RraRegState.pending);
      expect(tax.itemCount, 1);
    },
  );

  test('a request that never left is thrown as itself', () async {
    final notSent = RequestNotSentException('offline');
    tax.itemReplies
      ..clear()
      ..add(notSent);
    await expectLater(
      preRegister([_goods('1', state: RraRegState.pending)]),
      throwsA(same(notSent)),
    );
  });

  for (final (what, refusal) in <(String, Object Function())>[
    ('a code', () => RwApiResponse(resultCd: '910', resultMsg: 'bad class')),
    ('the server', () => RequestRefusedException('400')),
  ]) {
    test('an item RRA refuses ($what) does not stop the sale, and is not '
        'sent again at Pay', () async {
      tax.itemReplies
        ..clear()
        ..add(refusal())
        ..add(ok());
      final refused = _goods('1', state: RraRegState.pending);
      final fine = _goods('2', state: RraRegState.pending);
      await preRegister([refused, fine]);
      expect(tax.savedItems.map((v) => v.id), ['1', '2']);
      expect(store.state('2'), RraRegState.itemSaved);

      await preRegister([refused]);
      expect(tax.itemCount, 2, reason: 'not sent again in this launch');
      expect(store.state('1'), RraRegState.pending);
    });
  }

  test('a background run registering the item: Pay does not wait for it, '
      'it fails as in an outage', () async {
    final release = Completer<void>();
    final running = withRraVariantLock<void>('1', () => release.future);
    final thrown = await preRegister([
      _goods('1', state: RraRegState.pending),
    ]).then<Object?>((_) => null, onError: (Object e) => e);
    expect(thrown, isA<RequestOutcomeUnknownException>());
    expect(tax.itemCount, 0);
    release.complete();
    await running;
  });

  test('RRA slower than the sale\'s own limit: Pay stops waiting, fails as '
      'in an outage, and the registration finishes on its own', () async {
    rraPayRegisterBudget = const Duration(milliseconds: 10);
    final answer = Completer<RwApiResponse>();
    tax.itemReplies
      ..clear()
      ..add(answer.future);
    final thrown = await preRegister([
      _goods('1', state: RraRegState.pending),
    ]).then<Object?>((_) => null, onError: (Object e) => e);
    expect(thrown, isA<RequestOutcomeUnknownException>());
    expect(store.state('1'), RraRegState.pending);

    answer.complete(ok());
    await pumpEventQueue();
    expect(store.state('1'), RraRegState.itemSaved);
  });

  test('the sign check and the EBM lookup count in the same limit: slow '
      'together, Pay fails as in an outage before any call', () async {
    rraPayRegisterBudget = const Duration(milliseconds: 60);
    willSignDelay = () =>
        Future<void>.delayed(const Duration(milliseconds: 40));
    ebmDelay = () => Future<void>.delayed(const Duration(milliseconds: 40));
    final thrown = await preRegister([
      _goods('1', state: RraRegState.pending),
    ]).then<Object?>((_) => null, onError: (Object e) => e);
    expect(thrown, isA<RequestOutcomeUnknownException>());
    expect(willSignCalls, 1);
    expect(ebmLoads, 1);
    expect(tax.itemCount, 0);
    expect(order, isEmpty);
  });

  test('a sign check that never answers fails Pay within the limit', () async {
    rraPayRegisterBudget = const Duration(milliseconds: 10);
    final never = Completer<void>();
    willSignDelay = () => never.future;
    final thrown = await preRegister([
      _goods('1', state: RraRegState.pending),
    ]).then<Object?>((_) => null, onError: (Object e) => e);
    expect(thrown, isA<RequestOutcomeUnknownException>());
    expect(ebmLoads, 0);
    expect(order, isEmpty);
  });

  test('local mode: nothing', () async {
    LocalMode.debugSet(true);
    await preRegister([_goods('1', state: RraRegState.pending)]);
    expect(willSignCalls, 0);
    expect(order, isEmpty);
  });

  test('a sale EBM will not sign: nothing', () async {
    await preRegister([_goods('1', state: RraRegState.pending)], signs: false);
    expect(willSignCalls, 1);
    expect(ebmLoads, 0);
    expect(order, isEmpty);
  });

  test('no EBM row or no tax server: nothing', () async {
    ebm = null;
    await preRegister([_goods('1', state: RraRegState.pending)]);
    ebm = Ebm(
      bhfId: '04',
      tinNumber: 1,
      dvcSrlNo: '1',
      businessId: 'biz',
      branchId: 'b1',
      mrc: '',
      taxServerUrl: ' ',
    );
    await preRegister([_goods('1', state: RraRegState.pending)]);
    expect(ebmLoads, 2);
    expect(order, isEmpty);
  });

  test('without deps it uses the app wiring', () async {
    rraDefaultDeps = deps;
    await preRegisterPendingSaleVariants(
      variants: [_goods('1', state: RraRegState.pending)],
    );
    expect(tax.itemCount, 1);
    expect(store.state('1'), RraRegState.itemSaved);
  });
}
