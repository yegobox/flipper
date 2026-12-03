import 'dart:async';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_models/sync/utils/rra_stock_reporting.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart' as services_locator;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/sars.model.dart';

/// Concrete [TaxApi] fake that records the order + args of the RRA calls the
/// branch-transfer reporter makes. Only [saveStockItems] / [saveStockMaster]
/// are exercised; everything else falls through to [Mock.noSuchMethod].
class RecordingTaxApi extends Mock implements TaxApi {
  final List<String> order = [];
  final List<Map<String, dynamic>> ioCalls = [];

  final List<Variant> savedItems = [];
  RwApiResponse itemResponse = RwApiResponse(resultCd: '000', resultMsg: 'ok');

  @override
  Future<RwApiResponse> saveItem({
    required Variant variation,
    required String URI,
  }) async {
    order.add('item:${variation.id}');
    savedItems.add(variation);
    return itemResponse;
  }

  RwApiResponse ioResponse = RwApiResponse(resultCd: '000', resultMsg: 'ok');
  RwApiResponse masterResponse = RwApiResponse(
    resultCd: '000',
    resultMsg: 'ok',
  );

  @override
  Future<RwApiResponse> saveStockItems({
    required List<TransactionItem> items,
    bool updateMaster = true,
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
    String? sarNo,
    required String URI,
    num? invoiceNumber,
    num? approvedQty,
    bool includeCustomerFields = false,
  }) async {
    order.add('io:$sarTyCd');
    ioCalls.add({
      'sarTyCd': sarTyCd,
      'bhFId': bhFId,
      'tinNumber': tinNumber,
      'custTin': custTin,
      'custBhfId': custBhfId,
      'sarNo': sarNo,
      'invoiceNumber': invoiceNumber,
      'isStockIn': isStockIn,
      'includeCustomerFields': includeCustomerFields,
      'URI': URI,
      'itemCd': items.isNotEmpty ? items.first.itemCd : null,
      'taxTyCd': items.isNotEmpty ? items.first.taxTyCd : null,
      'ttCatCd': items.isNotEmpty ? items.first.ttCatCd : null,
    });
    return ioResponse;
  }

  @override
  Future<RwApiResponse> saveStockMaster({
    required Variant variant,
    required String URI,
    num? approvedQty,
    double? stockMasterQty,
  }) async {
    order.add('master:${variant.id}');
    return masterResponse;
  }
}

class MockSyncStrategy extends Mock implements SyncStrategy {}

class MockDatabaseSync extends Mock implements DatabaseSyncInterface {}

Ebm _ebm({
  required String branchId,
  required String bhfId,
  String? taxServerUrl,
  int tin = 999909695,
  bool vatEnabled = true,
  bool? ebmEnabled,
}) {
  return Ebm(
    bhfId: bhfId,
    tinNumber: tin,
    dvcSrlNo: 'dvc',
    taxServerUrl: taxServerUrl,
    businessId: 'biz1',
    branchId: branchId,
    vatEnabled: vatEnabled,
    ebmEnabled: ebmEnabled,
    mrc: 'mrc',
  );
}

Variant _variant({
  required String id,
  required String branchId,
  required Stock stock,
  String itemCd = 'RW2AMCT0000138',
  String? taxTyCd = 'B',
}) {
  return Variant(
    id: id,
    name: 'Tea',
    branchId: branchId,
    taxTyCd: taxTyCd,
    itemCd: itemCd,
    itemClsCd: '5020230602',
    itemTyCd: '2',
    supplyPrice: 25,
    retailPrice: 60,
    stock: stock,
  );
}

Variant _src({String? taxTyCd = 'B'}) => _variant(
  id: 'vSrc',
  branchId: 'branchA',
  taxTyCd: taxTyCd,
  stock: Stock(id: 'sSrc', branchId: 'branchA', currentStock: 7, rsdQty: 7),
);

/// A destination variant already registered at branch B under the test TIN.
Variant _dstRegistered() => _dst()
  ..tin = 999909695
  ..bhfId = '01'
  ..ebmSynced = true;

Variant _dst({String? taxTyCd = 'B'}) => _variant(
  id: 'vDst',
  branchId: 'branchB',
  taxTyCd: taxTyCd,
  // Destination branch registers its own itemCd for the shared item.
  itemCd: 'RW2AMCT0000999',
  stock: Stock(id: 'sDst', branchId: 'branchB', currentStock: 3, rsdQty: 3),
);

TransferRraLeg _outLeg({
  int sarNo = 100,
  String status = TransferRraLeg.pending,
}) => TransferRraLeg(
  id: 'leg-out',
  kind: TransferRraLeg.outKind,
  branchId: 'branchA',
  sarNo: sarNo,
  status: status,
  lines: const [
    TransferRraLegLine(itemId: 'l1', variantId: 'vSrc', qty: 3, name: 'Tea'),
  ],
);

TransferRraLeg _inLeg({String status = TransferRraLeg.pending}) =>
    TransferRraLeg(
      id: 'leg-in',
      kind: TransferRraLeg.inKind,
      branchId: 'branchB',
      sarNo: 200,
      orgSarNo: 100,
      status: status,
      lines: const [
        TransferRraLegLine(
          itemId: 'l1',
          variantId: 'vDst',
          qty: 3,
          name: 'Tea',
        ),
      ],
    );

InventoryRequest _request({
  List<TransferRraLeg>? outLegs,
  List<TransferRraLeg>? inLegs,
}) => InventoryRequest(
  id: 'req-1',
  mainBranchId: 'branchA',
  subBranchId: 'branchB',
  branchId: 'branchB',
  rraOutLegs: outLegs,
  rraInLegs: inLegs,
);

void main() {
  group('buildRraSaveStockItemsRequest — branch-transfer IN (04)', () {
    final item = TransactionItem(
      id: 'l1',
      name: 'Tea',
      qty: 3,
      price: 60,
      discount: 0,
      prc: 60,
      ttCatCd: 'B',
      itemCd: 'RW2AMCT0000138',
      itemClsCd: '5020230602',
      itemNm: 'Tea',
      itemTyCd: '2',
      supplyPrice: 25,
    );

    Map<String, dynamic> build({required bool includeCustomerFields}) {
      final line = mapRraStockIoItemToJson(item, bhfId: '01', itemSeq: 1);
      return buildRraSaveStockItemsRequest(
        items: [item],
        itemList: [line],
        tinNumber: '999909695',
        bhfId: '01',
        sarTyCd: StockInOutType.stockMovementIn,
        regTyCd: 'M',
        ocrnDt: '20260715',
        totalSupplyPrice: 75,
        totalvat: 0,
        totalAmount: 180,
        remark: 'Stock received from branch 00',
        sarNo: '200',
        orgSarNo: 100,
        saleCustomerName: 'Head Office',
        saleCustTin: '999909695',
        saleCustBhfId: '00',
        includeCustomerFields: includeCustomerFields,
      );
    }

    test('emits cust* on 04 when includeCustomerFields is set', () {
      final body = build(includeCustomerFields: true);
      expect(body['sarTyCd'], StockInOutType.stockMovementIn);
      expect(body['custNm'], 'Head Office');
      expect(body['custTin'], '999909695');
      expect(body['custBhfId'], '00');
    });

    test('omits cust* on 04 by default (other incoming paths unchanged)', () {
      final body = build(includeCustomerFields: false);
      expect(body.containsKey('custNm'), isFalse);
      expect(body.containsKey('custTin'), isFalse);
      expect(body.containsKey('custBhfId'), isFalse);
    });

    test('orgSarNo carries the linked source SAR', () {
      final body = build(includeCustomerFields: true);
      expect(body['orgSarNo'], 100);
      expect(body['sarNo'], '200');
    });
  });

  group('transfer RRA legs', () {
    late RecordingTaxApi tax;
    late MockSyncStrategy strategy;
    late MockDatabaseSync db;

    Ebm businessEbm() => _ebm(
      branchId: 'branchA',
      bhfId: '00',
      taxServerUrl: 'https://tax.example/',
    );

    Future<Variant?> variants(String id) async =>
        id == 'vSrc' ? _src() : (id == 'vDst' ? _dstRegistered() : null);

    void branchEbm(String branchId, Ebm? ebm) {
      when(
        () => db.ebm(
          branchId: branchId,
          fetchRemote: any(named: 'fetchRemote'),
        ),
      ).thenAnswer((_) async => ebm);
    }

    setUp(() async {
      await services_locator.getIt.reset();
      tax = RecordingTaxApi();
      strategy = MockSyncStrategy();
      db = MockDatabaseSync();

      services_locator.getIt.registerSingleton<TaxApi>(tax);
      services_locator.getIt.registerSingleton<SyncStrategy>(
        strategy,
        instanceName: 'strategy',
      );
      when(() => strategy.current).thenReturn(db);
      when(() => strategy.getStrategy(any())).thenReturn(db);
      when(
        () => db.updateStock(
          stockId: any(named: 'stockId'),
          ebmSynced: any(named: 'ebmSynced'),
        ),
      ).thenAnswer((_) async {});
      branchEbm('branchA', _ebm(branchId: 'branchA', bhfId: '00'));
      branchEbm('branchB', _ebm(branchId: 'branchB', bhfId: '01'));
    });

    tearDown(() async {
      await services_locator.getIt.reset();
    });

    group('openTransferRraLeg', () {
      test('reserves a SAR at the sender for the out leg', () async {
        final leg = await openTransferRraLeg(
          request: _request(),
          kind: TransferRraLeg.outKind,
          lines: const [
            TransferRraLegLine(
              itemId: 'l1',
              variantId: 'vSrc',
              qty: 3,
              name: 'Tea',
            ),
            TransferRraLegLine(
              itemId: 'l2',
              variantId: 'vSrc',
              qty: 0,
              name: 'Nothing sent',
            ),
          ],
          nextBranchSar: (branchId) async =>
              Sar(sarNo: 100, branchId: branchId),
        );

        expect(leg, isNotNull);
        expect(leg!.branchId, 'branchA');
        expect(leg.sarNo, 100);
        expect(leg.orgSarNo, isNull);
        expect(leg.status, TransferRraLeg.pending);
        expect(leg.lines.map((l) => l.itemId), ['l1'], reason: 'qty 0 dropped');
      });

      test('the in leg links to the out leg that sent its lines', () async {
        final request = _request(
          outLegs: [
            _outLeg(sarNo: 100),
            TransferRraLeg(
              id: 'leg-out-2',
              kind: TransferRraLeg.outKind,
              branchId: 'branchA',
              sarNo: 105,
              lines: const [
                TransferRraLegLine(
                  itemId: 'l9',
                  variantId: 'vOther',
                  qty: 1,
                  name: 'Other',
                ),
              ],
            ),
          ],
        );
        final leg = await openTransferRraLeg(
          request: request,
          kind: TransferRraLeg.inKind,
          lines: const [
            TransferRraLegLine(
              itemId: 'l1',
              variantId: 'vDst',
              qty: 2,
              name: 'Tea',
            ),
          ],
          nextBranchSar: (branchId) async =>
              Sar(sarNo: 200, branchId: branchId),
        );

        expect(leg!.branchId, 'branchB');
        expect(leg.sarNo, 200);
        expect(leg.orgSarNo, 100, reason: 'out leg 100 sent l1, not 105');
      });

      test('a side off EBM opens nothing and reserves no SAR', () async {
        branchEbm(
          'branchB',
          _ebm(branchId: 'branchB', bhfId: '01', vatEnabled: false),
        );
        var reserved = false;
        final leg = await openTransferRraLeg(
          request: _request(),
          kind: TransferRraLeg.inKind,
          lines: const [
            TransferRraLegLine(
              itemId: 'l1',
              variantId: 'vDst',
              qty: 3,
              name: 'Tea',
            ),
          ],
          nextBranchSar: (branchId) async {
            reserved = true;
            return Sar(sarNo: 1, branchId: branchId);
          },
        );

        expect(leg, isNull);
        expect(reserved, isFalse);
      });
    });

    group('linkedOutSarNo', () {
      test('falls back to the newest out leg, or none', () {
        expect(linkedOutSarNo(_request(), ['l1']), isNull);
        expect(
          linkedOutSarNo(_request(outLegs: [_outLeg(sarNo: 7)]), ['zz']),
          7,
        );
      });

      test('a dropped out leg links nothing', () {
        final dropped = _outLeg(sarNo: 0, status: TransferRraLeg.dropped);
        expect(linkedOutSarNo(_request(outLegs: [dropped]), ['l1']), isNull);
        expect(
          linkedOutSarNo(_request(outLegs: [_outLeg(sarNo: 7), dropped]), [
            'zz',
          ]),
          7,
        );
      });
    });

    group('a receiver off EBM', () {
      late List<Map<String, dynamic>> writes;
      late InventoryRequest stored;

      const lines = [
        TransferRraLegLine(
          itemId: 'l1',
          variantId: 'vDst',
          qty: 3,
          name: 'Tea',
        ),
      ];

      Future<BranchTransferRraResult> receive() => reportTransferLeg(
        request: stored,
        kind: TransferRraLeg.inKind,
        lines: lines,
        id: 'in_b1',
      );

      setUp(() {
        final savedServer = serverBranchEbmOn;
        addTearDown(() => serverBranchEbmOn = savedServer);
        serverBranchEbmOn = (_) async => false;
        writes = [];
        stored = _request(outLegs: [_outLeg()]);
        when(
          () => db.requests(requestId: any(named: 'requestId')),
        ).thenAnswer((_) async => [stored]);
        when(
          () => db.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          writes.add(
            Map<String, dynamic>.from(inv.namedArguments[#fields] as Map),
          );
        });
      });

      test('records the in leg once as dropped: no SAR, no lines', () async {
        branchEbm(
          'branchB',
          _ebm(branchId: 'branchB', bhfId: '01', vatEnabled: false),
        );

        final result = await receive();

        expect(result.attempted, isFalse);
        expect(tax.order, isEmpty);
        final legs = (writes.single['rraInLegs'] as List)
            .map((m) => TransferRraLeg.fromMap(Map<String, dynamic>.from(m)))
            .toList();
        expect(legs.single.id, 'in_b1');
        expect(legs.single.status, TransferRraLeg.dropped);
        expect(legs.single.isDone, isTrue);
        expect(legs.single.lines, isEmpty);
        expect(legs.single.sarNo, 0);
        expect(legs.single.branchId, 'branchB');
      });

      test('a recorded drop is never opened or posted again', () async {
        stored = _request(
          outLegs: [_outLeg()],
          inLegs: [
            const TransferRraLeg(
              id: 'in_b1',
              kind: TransferRraLeg.inKind,
              branchId: 'branchB',
              sarNo: 0,
              lines: [],
              status: TransferRraLeg.dropped,
            ),
          ],
        );
        // Even once the branch is on EBM: goods received while it was off
        // are not posted as late 04s.
        final result = await receive();

        expect(result.attempted, isFalse);
        expect(writes, isEmpty);
        expect(tax.order, isEmpty);
        expect(
          await retryPendingTransferLegs(
            branchId: 'branchB',
            requests: [stored],
          ),
          0,
        );
        expect(tax.order, isEmpty);
      });

      void localOff() =>
          when(
            () => db.ebm(
              branchId: 'branchB',
              fetchRemote: any(named: 'fetchRemote'),
            ),
          ).thenAnswer(
            (_) async =>
                _ebm(branchId: 'branchB', bhfId: '01', vatEnabled: false),
          );

      test(
        'a stale local "off" row: the server says on, nothing dropped',
        () async {
          // Went on EBM on another device; this one still holds the old row.
          localOff();
          final asked = <String>[];
          serverBranchEbmOn = (b) async {
            asked.add(b);
            return true;
          };

          final result = await receive();

          expect(result.attempted, isFalse);
          expect(writes, isEmpty, reason: 'the 04 stays possible');
          expect(asked, ['branchB']);
        },
      );

      test('a failed server read never counts the cached "off"', () async {
        // ebm(fetchRemote: true) falls back to the cache when Supabase
        // fails, so it says "off" here too; only the server-only read counts.
        localOff();
        serverBranchEbmOn = (_) async => throw Exception('offline');
        await receive();
        expect(writes, isEmpty);

        serverBranchEbmOn = (_) async => null; // no row on the server
        await receive();
        expect(writes, isEmpty);

        final saved = transferEbmConfirmTimeout;
        addTearDown(() => transferEbmConfirmTimeout = saved);
        transferEbmConfirmTimeout = const Duration(milliseconds: 20);
        serverBranchEbmOn = (_) => Completer<bool?>().future;
        await receive();
        expect(writes, isEmpty);
      });

      test(
        'a leg opened while the server was read is not overwritten',
        () async {
          localOff();
          // Another sweep opened, stored and posted in_b1 meanwhile.
          final opened = TransferRraLeg(
            id: 'in_b1',
            kind: TransferRraLeg.inKind,
            branchId: 'branchB',
            sarNo: 201,
            orgSarNo: 100,
            status: TransferRraLeg.synced,
            lines: lines,
          );
          serverBranchEbmOn = (_) async {
            when(
              () => db.requests(requestId: any(named: 'requestId')),
            ).thenAnswer(
              (_) async => [
                _request(outLegs: [_outLeg()], inLegs: [opened]),
              ],
            );
            return false;
          };

          final result = await receive();

          expect(result.attempted, isFalse);
          expect(writes, isEmpty, reason: 'the posted 04 stays as it is');
        },
      );

      test('an EBM row not on this device yet records nothing', () async {
        branchEbm('branchB', null);

        final result = await receive();

        expect(result.attempted, isFalse);
        expect(writes, isEmpty, reason: 'unknown is asked again next time');
      });

      test('without a fixed id nothing is recorded', () async {
        branchEbm(
          'branchB',
          _ebm(branchId: 'branchB', bhfId: '01', vatEnabled: false),
        );
        final result = await reportTransferLeg(
          request: stored,
          kind: TransferRraLeg.inKind,
          lines: lines,
        );
        expect(result.attempted, isFalse);
        expect(writes, isEmpty);
      });
    });

    group('postTransferRraLeg', () {
      test('out leg: 13 at the sender, then its stock master', () async {
        final posted = await postTransferRraLeg(
          request: _request(),
          leg: _outLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(posted.status, TransferRraLeg.synced);
        expect(posted.error, isNull);
        expect(tax.order, ['io:13', 'master:vSrc']);
        final out = tax.ioCalls.single;
        expect(out['sarTyCd'], StockInOutType.stockMovementOut);
        expect(out['bhFId'], '00');
        expect(out['custBhfId'], '01');
        expect(out['custTin'], '999909695');
        expect(out['isStockIn'], isFalse);
        expect(out['includeCustomerFields'], isFalse);
        expect(out['sarNo'], '100');
        expect(out['invoiceNumber'], 100);
        expect(out['URI'], 'https://tax.example/');
        expect(out['itemCd'], 'RW2AMCT0000138');
        verify(
          () => db.updateStock(stockId: 'sSrc', ebmSynced: true),
        ).called(1);
      });

      test('in leg: 04 at the receiver, linked to the out SAR', () async {
        final posted = await postTransferRraLeg(
          request: _request(),
          leg: _inLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(posted.isSynced, isTrue);
        expect(tax.order, ['io:04', 'master:vDst']);
        final incoming = tax.ioCalls.single;
        expect(incoming['sarTyCd'], StockInOutType.stockMovementIn);
        expect(incoming['bhFId'], '01');
        expect(incoming['custBhfId'], '00');
        expect(incoming['isStockIn'], isTrue);
        expect(incoming['includeCustomerFields'], isTrue);
        expect(incoming['sarNo'], '200');
        expect(incoming['invoiceNumber'], 100, reason: 'orgSarNo = out SAR');
        expect(incoming['itemCd'], 'RW2AMCT0000999');
      });

      test(
        'in leg: registers an unregistered item at the receiver first',
        () async {
          final persisted = <Variant>[];
          final posted = await postTransferRraLeg(
            request: _request(),
            leg: _inLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: (id) async => id == 'vDst' ? _dst() : null,
            persistVariant: (v) async => persisted.add(v),
          );

          expect(posted.isSynced, isTrue);
          expect(tax.order, ['item:vDst', 'io:04', 'master:vDst']);
          final saved = tax.savedItems.single;
          expect(saved.bhfId, '01', reason: 'receiver branch code');
          expect(saved.tin, 999909695);
          expect(persisted.single.ebmSynced, isTrue);
        },
      );

      test(
        'in leg: an item with no itemCd gets one before it is registered',
        () async {
          when(
            () => db.itemCode(
              branchId: any(named: 'branchId'),
              countryCode: any(named: 'countryCode'),
              productType: any(named: 'productType'),
              packagingUnit: any(named: 'packagingUnit'),
              quantityUnit: any(named: 'quantityUnit'),
            ),
          ).thenAnswer((_) async => 'RW2NTCT0000777');
          final uncoded = _dst()..itemCd = null;

          final posted = await postTransferRraLeg(
            request: _request(),
            leg: _inLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: (id) async => id == 'vDst' ? uncoded : null,
            persistVariant: (_) async {},
          );

          expect(posted.isSynced, isTrue);
          expect(tax.savedItems.single.itemCd, 'RW2NTCT0000777');
          expect(tax.ioCalls.single['itemCd'], 'RW2NTCT0000777');
          verify(
            () => db.itemCode(
              branchId: 'branchB',
              countryCode: 'RW',
              productType: '2',
              packagingUnit: any(named: 'packagingUnit'),
              quantityUnit: 'CT',
            ),
          ).called(1);
        },
      );

      test(
        'in leg: no out leg (non-EBM sender) is 04 with orgSarNo 0',
        () async {
          branchEbm('branchA', null);
          final posted = await postTransferRraLeg(
            request: _request(),
            leg: TransferRraLeg(
              id: 'leg-in',
              kind: TransferRraLeg.inKind,
              branchId: 'branchB',
              sarNo: 200,
              lines: _inLeg().lines,
            ),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: (id) async => id == 'vDst' ? _dst() : null,
            persistVariant: (_) async {},
          );

          expect(posted.isSynced, isTrue);
          final incoming = tax.ioCalls.single;
          expect(incoming['sarTyCd'], StockInOutType.stockMovementIn);
          expect(incoming['invoiceNumber'], 0);
          expect(incoming['custBhfId'], isNull, reason: 'sender not on EBM');
          expect(tax.order.first, 'item:vDst');
        },
      );

      test('in leg: a failed item registration stops before the 04', () async {
        tax.itemResponse = RwApiResponse(
          resultCd: '910',
          resultMsg: 'bad item',
        );
        final posted = await postTransferRraLeg(
          request: _request(),
          leg: _inLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: (id) async => id == 'vDst' ? _dst() : null,
          persistVariant: (_) async {},
        );

        expect(posted.status, TransferRraLeg.failed);
        expect(tax.order, ['item:vDst']);
      });

      test('out leg never registers items', () async {
        await postTransferRraLeg(
          request: _request(),
          leg: _outLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: (id) async => id == 'vSrc' ? _src() : null,
        );
        expect(tax.savedItems, isEmpty);
      });

      test(
        'a sender on EBM still posts 13 when the receiver is off EBM',
        () async {
          branchEbm(
            'branchB',
            _ebm(branchId: 'branchB', bhfId: '01', ebmEnabled: false),
          );

          final posted = await postTransferRraLeg(
            request: _request(),
            leg: _outLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: variants,
          );

          expect(posted.isSynced, isTrue);
          expect(
            tax.ioCalls.single['sarTyCd'],
            StockInOutType.stockMovementOut,
          );
          // RRA rejects a 13 without it ("<custBhfId> : required").
          expect(tax.ioCalls.single['custBhfId'], '01');
        },
      );

      test(
        'a receiver with no branch code fails the 13 before posting',
        () async {
          for (final ebm in [
            null,
            _ebm(branchId: 'branchB', bhfId: ' ', ebmEnabled: false),
          ]) {
            branchEbm('branchB', ebm);

            final posted = await postTransferRraLeg(
              request: _request(),
              leg: _outLeg(),
              businessId: 'biz1',
              resolveEbm: (_) async => businessEbm(),
              resolveVariant: variants,
            );

            expect(posted.status, TransferRraLeg.failed);
            expect(posted.error, contains('branch code'));
            expect(posted.sarNo, _outLeg().sarNo, reason: 'kept for retry');
          }
          expect(tax.ioCalls, isEmpty);
        },
      );

      test('an uncoded line defaults per branch VAT: D off VAT', () async {
        branchEbm(
          'branchB',
          _ebm(
            branchId: 'branchB',
            bhfId: '01',
            vatEnabled: false,
            ebmEnabled: true,
          ),
        );

        await postTransferRraLeg(
          request: _request(),
          leg: _inLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: (id) async => _dst(taxTyCd: null),
          persistVariant: (_) async {},
        );

        expect(tax.ioCalls.single['taxTyCd'], 'D');
        expect(tax.ioCalls.single['ttCatCd'], 'D');
      });

      test('an RRA rejection marks the leg failed, no master', () async {
        tax.ioResponse = RwApiResponse(resultCd: '910', resultMsg: 'Bad SAR');

        final posted = await postTransferRraLeg(
          request: _request(),
          leg: _outLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(posted.status, TransferRraLeg.failed);
        expect(posted.error, contains('Bad SAR'));
        expect(posted.attemptedAt, isNotNull);
        expect(tax.order, ['io:13']);
      });

      test('a failed stock master leaves the leg failed', () async {
        tax.masterResponse = RwApiResponse(resultCd: '999', resultMsg: 'x');

        final posted = await postTransferRraLeg(
          request: _request(),
          leg: _outLeg(),
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(posted.status, TransferRraLeg.failed);
        verifyNever(
          () => db.updateStock(stockId: any(named: 'stockId'), ebmSynced: true),
        );
      });

      test(
        'no business EBM, no branch code or no item: failed, no post',
        () async {
          final noBusiness = await postTransferRraLeg(
            request: _request(),
            leg: _outLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => null,
            resolveVariant: variants,
          );
          expect(noBusiness.status, TransferRraLeg.failed);

          branchEbm('branchA', _ebm(branchId: 'branchA', bhfId: ''));
          final noBhf = await postTransferRraLeg(
            request: _request(),
            leg: _outLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: variants,
          );
          expect(noBhf.status, TransferRraLeg.failed);

          branchEbm('branchA', _ebm(branchId: 'branchA', bhfId: '00'));
          final noItem = await postTransferRraLeg(
            request: _request(),
            leg: _outLeg(),
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: (_) async => null,
          );
          expect(noItem.status, TransferRraLeg.failed);
          expect(tax.order, isEmpty);
        },
      );
    });

    group('saveTransferRraLeg', () {
      late Map<String, dynamic> written;

      setUp(() {
        written = {};
        when(
          () => db.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          written = Map<String, dynamic>.from(
            inv.namedArguments[#fields] as Map,
          );
        });
      });

      test('replaces a leg with the same id and keeps the others', () async {
        final stored = _request(
          outLegs: [
            _outLeg(),
            TransferRraLeg(
              id: 'leg-out-2',
              kind: TransferRraLeg.outKind,
              branchId: 'branchA',
              sarNo: 105,
              lines: const [],
            ),
          ],
        );
        when(
          () => db.requests(requestId: 'req-1'),
        ).thenAnswer((_) async => [stored]);

        await saveTransferRraLeg(
          requestId: 'req-1',
          leg: _outLeg().copyWith(status: TransferRraLeg.synced),
        );

        final legs = TransferRraLeg.parseAll(written['rraOutLegs']);
        expect(written.keys, ['rraOutLegs'], reason: 'sender field only');
        expect(legs.map((l) => l.id), ['leg-out', 'leg-out-2']);
        expect(legs.first.isSynced, isTrue);
      });

      test('appends a new in leg to the receiver field', () async {
        when(
          () => db.requests(requestId: 'req-1'),
        ).thenAnswer((_) async => [_request()]);

        await saveTransferRraLeg(requestId: 'req-1', leg: _inLeg());

        expect(written.keys, ['rraInLegs']);
        expect(
          TransferRraLeg.parseAll(written['rraInLegs']).single.id,
          'leg-in',
        );
      });
    });

    group('retryPendingTransferLegs', () {
      test(
        're-sends only this branch\'s unsynced legs, with their stored SAR',
        () async {
          when(
            () => db.requests(requestId: 'req-1'),
          ).thenAnswer((_) async => [_request()]);
          when(
            () => db.updateStockRequestFields(
              requestId: any(named: 'requestId'),
              fields: any(named: 'fields'),
            ),
          ).thenAnswer((_) async {});

          final request = _request(
            outLegs: [
              _outLeg(sarNo: 100, status: TransferRraLeg.failed),
              TransferRraLeg(
                id: 'done',
                kind: TransferRraLeg.outKind,
                branchId: 'branchA',
                sarNo: 90,
                status: TransferRraLeg.synced,
                lines: const [],
              ),
            ],
            // The receiver's leg is the receiver's to retry.
            inLegs: [_inLeg(status: TransferRraLeg.failed)],
          );

          final synced = await retryPendingTransferLegs(
            branchId: 'branchA',
            requests: [request],
            businessId: 'biz1',
            resolveEbm: (_) async => businessEbm(),
            resolveVariant: variants,
          );

          expect(synced, 1);
          expect(tax.order, ['io:13', 'master:vSrc']);
          expect(tax.ioCalls.single['sarNo'], '100', reason: 'same SAR');
          // The posting lease first, then the outcome.
          verify(
            () => db.updateStockRequestFields(
              requestId: 'req-1',
              fields: any(named: 'fields'),
            ),
          ).called(2);
        },
      );

      test('a leg another sweep is posting is left alone', () async {
        final request = _request(
          outLegs: [
            _outLeg(status: TransferRraLeg.posting).copyWith(
              status: TransferRraLeg.posting,
              attemptedAt: DateTime.now().toUtc(),
            ),
          ],
        );

        final synced = await retryPendingTransferLegs(
          branchId: 'branchA',
          requests: [request],
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(synced, 0);
        expect(tax.order, isEmpty);
      });

      test('an expired lease is posted again', () async {
        when(
          () => db.requests(requestId: 'req-1'),
        ).thenAnswer((_) async => [_request()]);
        when(
          () => db.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((_) async {});
        final request = _request(
          outLegs: [
            _outLeg().copyWith(
              status: TransferRraLeg.posting,
              attemptedAt: DateTime.now().toUtc().subtract(
                const Duration(minutes: 5),
              ),
            ),
          ],
        );

        final synced = await retryPendingTransferLegs(
          branchId: 'branchA',
          requests: [request],
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );
        expect(synced, 1);
      });
    });

    group('reverse and idempotent legs', () {
      test('a reverse leg is a 16 at the receiver, linked to the 04', () async {
        final reverse = TransferRraLeg(
          id: 'rev_c1',
          kind: TransferRraLeg.reverseKind,
          branchId: 'branchB',
          sarNo: 300,
          orgSarNo: 200,
          lines: const [
            TransferRraLegLine(
              itemId: 'l1',
              variantId: 'vDst',
              qty: 2,
              name: 'Tea',
            ),
          ],
        );
        final posted = await postTransferRraLeg(
          request: _request(),
          leg: reverse,
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(posted.isSynced, isTrue);
        final io = tax.ioCalls.single;
        expect(io['sarTyCd'], StockInOutType.adjustmentOut);
        expect(io['bhFId'], '01');
        expect(io['isStockIn'], isFalse);
        expect(io['sarNo'], '300');
        expect(io['invoiceNumber'], 200);
        expect(transferLegField(TransferRraLeg.reverseKind), 'rraInLegs');
      });

      test('a reverse leg opens at the receiver with the given 04', () async {
        final leg = await openTransferRraLeg(
          request: _request(),
          kind: TransferRraLeg.reverseKind,
          id: 'rev_c1',
          orgSarNo: 200,
          lines: const [
            TransferRraLegLine(
              itemId: 'l1',
              variantId: 'vDst',
              qty: 2,
              name: 'Tea',
            ),
          ],
          nextBranchSar: (b) async => Sar(sarNo: 301, branchId: b),
        );
        expect(leg!.id, 'rev_c1');
        expect(leg.branchId, 'branchB');
        expect(leg.orgSarNo, 200);
      });

      test('a leg with a known id is not opened or posted twice', () async {
        final request = _request(
          inLegs: [_inLeg(status: TransferRraLeg.synced)],
        );
        final result = await reportTransferLeg(
          request: request,
          kind: TransferRraLeg.inKind,
          id: 'leg-in',
          lines: const [],
        );
        expect(result.succeeded, isTrue);
        expect(tax.order, isEmpty);
      });
    });

    group('trimUnpostedTransferLeg', () {
      late Map<String, dynamic> written;

      TransferRraLeg twoLines({String status = TransferRraLeg.pending}) =>
          TransferRraLeg(
            id: 'leg-in',
            kind: TransferRraLeg.inKind,
            branchId: 'branchB',
            sarNo: 200,
            status: status,
            lines: const [
              TransferRraLegLine(
                itemId: 'l1',
                variantId: 'vDst',
                qty: 3,
                name: 'Tea',
              ),
              TransferRraLegLine(
                itemId: 'l2',
                variantId: 'vDst2',
                qty: 2,
                name: 'Milk',
              ),
            ],
          );

      void stored(TransferRraLeg leg) =>
          when(() => db.requests(requestId: 'req-1')).thenAnswer(
            (_) async => [
              _request(inLegs: [leg]),
            ],
          );

      Future<bool> trim(String itemId, int qty) => trimUnpostedTransferLeg(
        requestId: 'req-1',
        kind: TransferRraLeg.inKind,
        legId: 'leg-in',
        itemId: itemId,
        qty: qty,
      );

      setUp(() {
        written = {};
        when(
          () => db.updateStockRequestFields(
            requestId: any(named: 'requestId'),
            fields: any(named: 'fields'),
          ),
        ).thenAnswer((inv) async {
          written = Map<String, dynamic>.from(
            inv.namedArguments[#fields] as Map,
          );
        });
      });

      test('takes the units out of an unposted 04', () async {
        stored(twoLines(status: TransferRraLeg.failed));
        expect(await trim('l1', 3), isTrue);
        final leg = TransferRraLeg.parseAll(written['rraInLegs']).single;
        expect(leg.lines.map((l) => l.itemId), ['l2']);
        expect(leg.status, TransferRraLeg.failed, reason: 'still to post');
        expect(leg.sarNo, 200);
      });

      test('a leg left empty is dropped and never posted', () async {
        stored(_inLeg());
        expect(await trim('l1', 3), isTrue);
        final leg = TransferRraLeg.parseAll(written['rraInLegs']).single;
        expect(leg.lines, isEmpty);
        expect(leg.status, TransferRraLeg.dropped);
        expect(leg.isDone, isTrue);

        final synced = await retryPendingTransferLegs(
          branchId: 'branchB',
          requests: [
            _request(inLegs: [leg]),
          ],
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );
        expect(synced, 0);
        expect(tax.order, isEmpty);
      });

      test('a posted or leased leg is not changed', () async {
        stored(_inLeg(status: TransferRraLeg.synced));
        expect(await trim('l1', 3), isFalse, reason: 'needs a 16');
        stored(
          _inLeg().copyWith(
            status: TransferRraLeg.posting,
            attemptedAt: DateTime.now().toUtc(),
          ),
        );
        expect(await trim('l1', 3), isFalse, reason: 'try again later');
        expect(written, isEmpty);
      });

      test('a leg that was never opened has nothing to trim', () async {
        when(
          () => db.requests(requestId: 'req-1'),
        ).thenAnswer((_) async => [_request()]);
        expect(await trim('l1', 3), isTrue);
        expect(written, isEmpty);
      });

      test('a retry posts the stored lines, not a stale copy', () async {
        final stale = twoLines();
        // Since the sweep read it, l2 was taken back (its variant is gone
        // too, so posting the stale copy would fail).
        stored(stale.copyWith(lines: [stale.lines.first]));

        final synced = await retryPendingTransferLegs(
          branchId: 'branchB',
          requests: [
            _request(inLegs: [stale]),
          ],
          businessId: 'biz1',
          resolveEbm: (_) async => businessEbm(),
          resolveVariant: variants,
        );

        expect(synced, 1);
        expect(tax.order.first, 'io:04');
        expect(tax.order.where((o) => o.startsWith('master:')), hasLength(1));
      });
    });
  });

  group('userFacingBranchTransferRraFailure', () {
    test('maps connection refused to a short customer-safe message', () {
      const raw =
          'Exception: Unexpected error occurred: The connection errored: '
          'The remote computer refused the network connection '
          'DioException [connection error]: SocketException';
      final msg = userFacingBranchTransferRraFailure(raw);
      expect(msg.toLowerCase(), isNot(contains('dioexception')));
      expect(msg.toLowerCase(), isNot(contains('socketexception')));
      expect(msg, contains('tax server'));
    });

    test('keeps short RRA business messages', () {
      expect(
        userFacingBranchTransferRraFailure('rejected'),
        contains('rejected'),
      );
    });
  });
}
