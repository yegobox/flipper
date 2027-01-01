import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/mixins/previewCart.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flipper_models/providers/pay_button_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test --no-pub --dart-define=FLUTTER_TEST_ENV=true test/pay_pre_register_rra_test.dart
//
// POS Pay registers (saveItems only) a cart item RRA never accepted before
// the sale goes on. A cart without one reads and sends what it did before.
// When RRA is silent the sale fails like any RRA outage: the cart stays
// open and no stock moves.

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockSettings extends Mock implements SettingsService {}

class _MockRepo extends Mock implements Repository {}

/// [LocalStorage] with real string keys (the pre-sale stock snapshot).
class _Box extends Mock implements LocalStorage {
  final Map<String, String> strings = {};

  @override
  String? readString({required String key}) => strings[key];

  @override
  Future<void> writeString({required String key, required String value}) async {
    strings[key] = value;
  }

  @override
  void remove({required String key}) => strings.remove(key);
}

/// Records saveItems in [order] and answers with [reply].
class _Tax extends Mock implements TaxApi {
  _Tax(this.order);
  final List<String> order;
  RwApiResponse reply = RwApiResponse(resultCd: '000', resultMsg: 'ok');

  @override
  Future<RwApiResponse> saveItem({
    required Variant variation,
    required String URI,
  }) async {
    order.add('saveItems:${variation.id}');
    return reply;
  }
}

class _Store implements RraRegStateStore {
  final Map<String, String> states = {};

  @override
  Future<RraRegSnapshot?> read(String variantId) async {
    final state = states[variantId];
    return state == null ? null : RraRegSnapshot(state: state);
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
    if (state != null) states[variantId] = state;
  }

  @override
  Future<List<({Variant variant, RraRegSnapshot snap})>> candidates(
    String branchId, {
    required DateTime legacyCutoff,
    int limit = 40,
  }) async => const [];
}

class _Host extends ConsumerStatefulWidget {
  const _Host({super.key});

  @override
  ConsumerState<_Host> createState() => _HostState();
}

class _HostState extends ConsumerState<_Host>
    with TextEditingControllersMixin, TransactionMixinOld, PreviewCartMixin {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Stops the flow at the step after the pre-sale work, so a test sees what
/// ran before the sale would go to RRA.
class _StopAfterPreSale implements Exception {}

final _ebm = Ebm(
  bhfId: '00',
  tinNumber: 999909695,
  dvcSrlNo: 'dvc',
  taxServerUrl: 'http://vsdc/',
  businessId: 'biz',
  branchId: 'b1',
  mrc: 'mrc',
);

void main() {
  late _Box box;
  late _MockCapella capella;
  late _Tax tax;
  late _Store store;
  late List<String> order;
  late ProviderContainer container;
  late Variant cartVariant;
  late _MockSettings settings;
  final hostKey = GlobalKey<_HostState>();

  final transaction = ITransaction(
    id: 'tx-1',
    branchId: 'b1',
    agentId: 'agent-1',
    updatedAt: DateTime.utc(2027, 1, 1),
    status: PENDING,
    transactionType: 'sale',
    paymentType: 'CASH',
    cashReceived: 0,
    customerChangeDue: 0,
    isIncome: true,
    isExpense: false,
    subTotal: 150,
  );

  final line = TransactionItem(
    id: 'line-1',
    name: 'Juice',
    transactionId: 'tx-1',
    branchId: 'b1',
    variantId: 'v1',
    itemTyCd: '2',
    qty: 1,
    price: 150,
    prc: 150,
    discount: 0,
    ttCatCd: 'B',
  );

  Variant variant({String? state}) => Variant(
    id: 'v1',
    name: 'Juice',
    branchId: 'b1',
    itemCd: 'RW2CTBJ0000001',
    itemClsCd: '5020230602',
    itemTyCd: '2',
    taxTyCd: 'B',
    retailPrice: 150,
    stockId: 's1',
    rraRegState: state,
  );

  setUpAll(() {
    registerFallbackValue(Strategy.capella);
    registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
  });

  setUp(() async {
    await getIt.reset();
    resetRraRegisterState();
    LocalMode.debugSet(false);
    order = [];
    box = _Box();
    capella = _MockCapella();
    tax = _Tax(order);
    store = _Store();
    cartVariant = variant();
    final strategy = _MockSyncStrategy();
    settings = _MockSettings();
    final repo = _MockRepo();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(KeyPadService());
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    locator.registerSingleton<SettingsService>(settings);
    when(() => strategy.getStrategy(any())).thenReturn(capella);

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.isProformaMode()).thenReturn(false);
    when(() => box.isTrainingMode()).thenReturn(false);
    when(() => box.stopTaxService()).thenReturn(false);
    when(() => box.bhfId()).thenAnswer((_) async => '00');

    when(
      () => settings.isAllowSellingBelowStock(),
    ).thenAnswer((_) async => true);
    when(() => settings.isCurrencyDecimal).thenReturn(false);
    when(() => settings.enableTicketReviewWorkflow).thenReturn(false);

    when(
      () => capella.transactionItems(
        transactionId: 'tx-1',
        doneWithTransaction: false,
        active: true,
      ),
    ).thenAnswer((_) async => [line]);
    when(
      () => capella.batchGetVariantsByIds(any()),
    ).thenAnswer((_) async => {'v1': cartVariant});
    when(() => capella.batchGetStocksByIds(any())).thenAnswer(
      (_) async => {'s1': Stock(id: 's1', branchId: 'b1', currentStock: 6)},
    );
    when(
      () => capella.isTaxEnabled(
        businessId: any(named: 'businessId'),
        branchId: any(named: 'branchId'),
      ),
    ).thenAnswer((_) async => true);
    // Pay's sign check reads only the cached row, as finalizePayment does.
    when(
      () => capella.ebm(branchId: any(named: 'branchId'), fetchRemote: false),
    ).thenAnswer((_) async => _ebm);
    when(
      () => capella.isBranchEnableForPayment(
        currentBranchId: any(named: 'currentBranchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async {
      order.add('next_step');
      throw _StopAfterPreSale();
    });
    when(
      () => capella.updateTransaction(
        transactionId: any(named: 'transactionId'),
        status: any(named: 'status'),
        cashReceived: any(named: 'cashReceived'),
      ),
    ).thenAnswer((_) async => null);

    when(
      () => repo.upsert<Variant>(any()),
    ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    rraDefaultDeps = () => RraRegisterDeps(
      tax: tax,
      repository: repo,
      store: store,
      loadEbm: (_) async => _ebm,
      getVariant: (_) async => null,
      getStock: (_) async => null,
      currentBranchId: () => 'b1',
    );

    container = ProviderContainer(
      overrides: [
        canCollectPosPaymentProvider.overrideWithValue(true),
        effectiveSettlingTillTicketProvider.overrideWithValue(null),
        posCartDisplayItemsProvider.overrideWithValue(const []),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    resetRraRegisterState();
    LocalMode.debugSet(false);
    await locator.reset();
    await getIt.reset();
  });

  Future<_HostState> pumpHost(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(body: _Host(key: hostKey)),
        ),
      ),
    );
    return hostKey.currentState!;
  }

  /// Runs Pay; returns what it threw.
  Future<Object?> pay(WidgetTester tester, {ITransaction? sale}) async {
    final host = await pumpHost(tester);
    container
        .read(payButtonStateProvider.notifier)
        .startLoading(ButtonType.pay);
    Object? thrown;
    await tester.runAsync(() async {
      try {
        await host.startCompleteTransactionFlow(
          transactionId: 'tx-1',
          transactionHint: sale ?? transaction,
          completeTransaction: () {},
          paymentMethods: const [],
        );
      } catch (e) {
        thrown = e;
      }
    });
    await tester.pump();
    return thrown;
  }

  void expectNoStockMoved() {
    verifyNever(() => capella.batchDeductStocks(any()));
    verifyNever(() => capella.batchUpdateStocks(any()));
    verifyNever(
      () => capella.updateStock(
        stockId: any(named: 'stockId'),
        currentStock: any(named: 'currentStock'),
        rsdQty: any(named: 'rsdQty'),
      ),
    );
  }

  testWidgets('a cart of registered items: one variant read, no EBM '
      'lookup, no RRA call', (tester) async {
    expect(await pay(tester), isA<_StopAfterPreSale>());

    expect(order, ['next_step']);
    expect(verify(() => capella.batchGetVariantsByIds(captureAny())).captured, [
      ['v1'],
    ]);
    verifyNever(
      () => capella.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    );
    verifyNever(
      () => capella.isTaxEnabled(
        businessId: any(named: 'businessId'),
        branchId: any(named: 'branchId'),
      ),
    );
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('a never-registered item gets saveItems before the sale goes '
      'on', (tester) async {
    cartVariant = variant(state: RraRegState.pending);

    expect(await pay(tester), isA<_StopAfterPreSale>());

    expect(order, ['saveItems:v1', 'next_step']);
    expect(store.states['v1'], RraRegState.itemSaved);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('RRA silent on its saveItems: the cart stays open and no '
      'stock moves', (tester) async {
    cartVariant = variant(state: RraRegState.pending);
    tax.reply = RwApiResponse.fromJson(<String, dynamic>{
      'resultMsg': 'VSDC did not answer',
    });

    final thrown = await pay(tester);

    expect(thrown, isA<RequestOutcomeUnknownException>());
    expect(order, ['saveItems:v1']);
    expect(store.states['v1'], RraRegState.pending);
    verify(
      () => capella.updateTransaction(
        transactionId: 'tx-1',
        status: PENDING,
        cashReceived: any(named: 'cashReceived'),
      ),
    ).called(1);
    expectNoStockMoved();
    expect(box.strings, isEmpty);
    expect(container.read(payButtonStateProvider)[ButtonType.pay], isFalse);
    expect(find.textContaining('VSDC did not answer'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('review workflow on and paid in full: the sale is signed at '
      'its handover, so Pay sends nothing', (tester) async {
    cartVariant = variant(state: RraRegState.pending);
    when(() => settings.enableTicketReviewWorkflow).thenReturn(true);

    expect(await pay(tester), isA<_StopAfterPreSale>());

    expect(order, ['next_step']);
    expect(store.states['v1'], isNull);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('a later installment on a loan signs nothing, so Pay sends '
      'nothing', (tester) async {
    cartVariant = variant(state: RraRegState.pending);
    final installment = ITransaction(
      id: 'tx-1',
      branchId: 'b1',
      agentId: 'agent-1',
      updatedAt: DateTime.utc(2027, 1, 1),
      status: PENDING,
      transactionType: 'sale',
      paymentType: 'CASH',
      cashReceived: 50,
      customerChangeDue: 0,
      isIncome: true,
      isExpense: false,
      subTotal: 150,
      isLoan: true,
    );

    expect(await pay(tester, sale: installment), isA<_StopAfterPreSale>());

    expect(order, ['next_step']);
    expect(store.states['v1'], isNull);
    await tester.pump(const Duration(seconds: 11));
  });
}
