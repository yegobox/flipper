import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/sars.model.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'support/memory_rra_reg_store.dart';
import 'support/recording_tax_api.dart';

// flutter test --no-pub test/rw_tax_after_sale_resume_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// A half-registered item (RRA has it, not its opening stock-in) sells at
// once; after the sale's own stock steps, one background resume finishes it.

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockKeyPad extends Mock implements KeyPadService {}

class _MockRepository extends Mock implements Repository {}

class _FakeAnalytics extends Mock implements ProductAnalytics {
  final events = <(String, Map<String, Object?>)>[];
  @override
  Future<void> track(
    String eventName, {
    Map<String, Object?> properties = const {},
  }) async => events.add((eventName, properties));
}

/// Records the sale's stock-out instead of sending it.
class _Tax extends RWTax {
  _Tax(this.order);
  final List<String> order;

  @override
  Future<RwApiResponse> saveStockItems({
    required List<TransactionItem> items,
    required String tinNumber,
    required String bhFId,
    String? customerName,
    String? custTin,
    String? regTyCd = "A",
    required String sarTyCd,
    bool isStockIn = false,
    String? custBhfId,
    required double totalSupplyPrice,
    required double totalvat,
    required double totalAmount,
    required String remark,
    required DateTime ocrnDt,
    num? invoiceNumber,
    String? sarNo,
    num? approvedQty,
    bool updateMaster = true,
    required String URI,
    bool includeCustomerFields = false,
  }) async {
    order.add('sale_io:$sarTyCd');
    return ok();
  }
}

final _ebm = Ebm(
  bhfId: '00',
  tinNumber: 999909695,
  dvcSrlNo: 'dvc',
  taxServerUrl: 'https://tax.example/',
  businessId: 'biz1',
  branchId: 'b1',
  mrc: 'mrc',
  ebmEnabled: true,
);

void main() {
  late _MockDb db;
  late _MockBox box;
  late List<String> order;
  late RecordingTaxApi rra;
  late MemoryRraRegStore store;
  late _FakeAnalytics analytics;
  late Map<String, Variant> variants;

  final transaction = ITransaction(
    id: 'txn-1',
    branchId: 'b1',
    agentId: 'agent-1',
    status: 'completed',
    transactionType: 'sale',
    paymentType: 'CASH',
    cashReceived: 300,
    customerChangeDue: 0,
    updatedAt: DateTime.utc(2027, 1, 1),
    isIncome: true,
    isExpense: false,
    subTotal: 300,
    taxAmount: 0,
  );

  Variant variant({String? state}) => Variant(
    id: 'v1',
    name: 'Juice',
    branchId: 'b1',
    itemCd: 'RW2CTBJ0000001',
    itemClsCd: '5020230602',
    itemNm: 'Juice',
    itemTyCd: '2',
    taxTyCd: 'B',
    supplyPrice: 100,
    retailPrice: 150,
    stockId: 's-v1',
    rraRegState: state,
  );

  TransactionItem line() => TransactionItem(
    id: 'line-1',
    name: 'Juice',
    transactionId: transaction.id,
    branchId: 'b1',
    variantId: 'v1',
    itemTyCd: '2',
    qty: 2,
    price: 150,
    prc: 150,
    discount: 0,
    ttCatCd: 'B',
  );

  setUpAll(() {
    registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
  });

  setUp(() async {
    await getIt.reset();
    resetRraRegisterState();
    // Background runs claim a variant, then wait for other tills' claims.
    rraLeaseSettle = Duration.zero;
    LocalMode.debugSet(false);
    db = _MockDb();
    box = _MockBox();
    order = [];
    rra = RecordingTaxApi(order);
    store = MemoryRraRegStore(order);
    analytics = _FakeAnalytics();
    variants = {};
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    getIt.registerSingleton<TaxApi>(rra);
    getIt.registerSingleton<ProductAnalytics>(analytics);
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getBusinessId()).thenReturn('biz1');
    when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => box.remove(key: any(named: 'key'))).thenReturn(null);
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => _ebm);
    when(
      () => db.getSetting(businessId: any(named: 'businessId')),
    ).thenAnswer((_) async => null);
    when(
      () => db.getVariant(id: any(named: 'id')),
    ).thenAnswer((i) async => variants[i.namedArguments[#id]]);
    when(() => db.getStockById(id: any(named: 'id'))).thenAnswer(
      (_) async => Stock(id: 's-v1', branchId: 'b1', currentStock: 8),
    );

    final repo = _MockRepository();
    when(
      () => repo.upsert<Variant>(any()),
    ).thenAnswer((i) async => i.positionalArguments.first as Variant);
    rraSarAllocator = ({required repository, required branchId, ditto}) async =>
        Sar(sarNo: 101, branchId: branchId);
    rraDefaultDeps = () => RraRegisterDeps(
      tax: rra,
      repository: repo,
      store: store,
      loadEbm: (_) async => _ebm,
      getVariant: (id) async => variants[id],
      getStock: (_) async => Stock(id: 's-v1', branchId: 'b1', currentStock: 8),
      currentBranchId: () => 'b1',
      supports: (_) async => true,
    );
  });

  tearDown(() async {
    resetRraRegisterState();
    LocalMode.debugSet(false);
    await getIt.reset();
  });

  Future<void> sell() => _Tax(order).syncStockAfterSuccessfulSaveSales(
    receiptType: 'NS',
    items: [line()],
    transaction: transaction,
    highestInvcNo: 12,
    repository: _MockRepository(),
  );

  test('a half-registered item sells and is finished once, after the '
      "sale's stock steps", () async {
    variants['v1'] = variant(state: RraRegState.itemSaved);
    store.seed('v1', {
      'rraRegState': RraRegState.itemSaved,
      'rraOpeningQty': 10.0,
    });

    await sell();
    await pumpEventQueue();

    expect(order.where((o) => !o.startsWith('write:')).toList(), [
      'sale_io:11',
      'master:v1',
      'io:06:101',
      'master:v1',
    ]);
    expect(rra.itemCount, 0);
    expect(rra.ioCalls.single['qty'], 10);
    expect(rra.masterCalls.last['stockMasterQty'], 8);
    expect(store.state('v1'), RraRegState.done);
    final resumed = [
      for (final e in analytics.events)
        if (e.$1 == AnalyticsEvents.rraItemResumed) e.$2,
    ];
    expect(resumed.single['trigger'], 'after_sale');
  });

  test('a sale of registered items resumes nothing', () async {
    variants['v1'] = variant();
    await sell();
    await pumpEventQueue();
    expect(order, ['sale_io:11', 'master:v1']);
    expect(store.reads, 0);
  });
}
