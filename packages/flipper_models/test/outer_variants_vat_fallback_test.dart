import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flipper_models/providers/outer_variant_provider.dart';
import 'package:flipper_models/sync/models/paged_variants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/outer_variants_vat_fallback_test.dart

const _vatCodes = ['A', 'B', 'C', 'F', 'TT'];
const _nonVatCodes = ['D', 'F', 'TT'];

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

/// Answers the branch's EBM row from [ebmFor] and records the tax codes the
/// catalog query asked for.
class _FakeCapella extends Fake implements DatabaseSyncInterface {
  _FakeCapella(this.ebmFor);

  final Future<Ebm?> Function(String branchId, bool fetchRemote) ebmFor;
  final ebmCalls = <({String branchId, bool fetchRemote})>[];
  final taxTyCdsAsked = <List<String>?>[];

  @override
  Future<Ebm?> ebm({required String branchId, bool fetchRemote = true}) {
    ebmCalls.add((branchId: branchId, fetchRemote: fetchRemote));
    return ebmFor(branchId, fetchRemote);
  }

  @override
  Future<PagedVariants> variants({
    required String branchId,
    String? productId,
    int? page,
    String? variantId,
    String? name,
    String? bcd,
    String? pchsSttsCd,
    String? purchaseId,
    int? itemsPerPage,
    String? imptItemSttsCd,
    bool forPurchaseScreen = false,
    bool excludeApprovedInWaitingOrCanceledItems = false,
    bool fetchRemote = false,
    bool forImportScreen = false,
    bool? stockSynchronized,
    List<String>? taxTyCds,
    bool scanMode = false,
    String? itemTyCd,
    bool countTotal = true,
    bool? inStock,
    List<String>? excludeVariantIds,
  }) async {
    taxTyCdsAsked.add(taxTyCds);
    return PagedVariants(
      variants: [Variant(id: 'v1', name: 'v1', branchId: branchId)],
      totalCount: 1,
    );
  }
}

Ebm _ebm(String branchId, {bool? vatEnabled}) => Ebm(
  bhfId: '00',
  tinNumber: 123456789,
  dvcSrlNo: 'dvc',
  businessId: 'biz',
  branchId: branchId,
  mrc: 'mrc',
  vatEnabled: vatEnabled,
);

/// The POS catalog lists only the tax codes the branch's VAT status allows.
/// A missing or failed EBM lookup is "unknown", never "VAT off": the box flag
/// cached for that branch stands in, so a VAT shop never sells D. The flag is
/// one global key, so another branch's value never stands in.
void main() {
  late _MockSyncStrategy strategy;
  late _MockBox box;
  late ProviderContainer container;

  Future<List<String>?> catalogCodesFor(
    String branchId,
    _FakeCapella capella,
  ) async {
    when(() => strategy.current).thenReturn(capella);
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    await container.read(outerVariantsProvider(branchId).future);
    return capella.taxTyCdsAsked.single;
  }

  setUpAll(() => registerFallbackValue(Strategy.capella));

  setUp(() async {
    await getIt.reset();
    strategy = _MockSyncStrategy();
    box = _MockBox();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.vatEnabled()).thenReturn(true);
    // The cached flag was read for b1.
    when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn('b1');
    container = ProviderContainer();
  });

  tearDown(() => container.dispose());

  test('no row keeps the flag cached for this branch', () async {
    final capella = _FakeCapella((_, _) async => null);

    expect(await catalogCodesFor('b1', capella), _vatCodes);
    // Local first, then one remote try before falling back.
    expect(capella.ebmCalls, [
      (branchId: 'b1', fetchRemote: false),
      (branchId: 'b1', fetchRemote: true),
    ]);
  });

  test('a failed lookup keeps the flag cached for this branch', () async {
    final capella = _FakeCapella(
      (_, _) async => throw Exception('ditto unavailable'),
    );

    expect(await catalogCodesFor('b1', capella), _vatCodes);
  });

  test('a cached "off" for this branch stays off', () async {
    when(() => box.vatEnabled()).thenReturn(false);
    final capella = _FakeCapella((_, _) async => null);

    expect(await catalogCodesFor('b1', capella), _nonVatCodes);
  });

  test('another branch without a row is not VAT', () async {
    final capella = _FakeCapella((_, _) async => null);

    expect(await catalogCodesFor('b2', capella), _nonVatCodes);
    verifyNever(() => box.vatEnabled());
  });

  test(
    'after switching from a VAT branch, a failed lookup is not VAT',
    () async {
      // The till moved to b2; the global flag still holds b1's "VAT on".
      when(() => box.getBranchId()).thenReturn('b2');
      final capella = _FakeCapella(
        (_, _) async => throw Exception('ditto unavailable'),
      );

      expect(await catalogCodesFor('b2', capella), _nonVatCodes);
    },
  );

  test('a flag with no recorded branch is not used', () async {
    when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn(null);
    final capella = _FakeCapella((_, _) async => null);

    expect(await catalogCodesFor('b1', capella), _nonVatCodes);
  });

  test('a real row decides, whatever the cache says', () async {
    final vatShop = _FakeCapella(
      (branchId, _) async => _ebm(branchId, vatEnabled: true),
    );
    expect(await catalogCodesFor('b2', vatShop), _vatCodes);
    expect(vatShop.ebmCalls, hasLength(1));

    final nonVatShop = _FakeCapella(
      (branchId, remote) async =>
          remote ? _ebm(branchId, vatEnabled: false) : null,
    );
    expect(await catalogCodesFor('b1', nonVatShop), _nonVatCodes);
  });
}
