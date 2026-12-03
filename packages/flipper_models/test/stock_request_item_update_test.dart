import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/capella/mixins/stock_mixin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/repository.dart';
import 'package:talker/talker.dart';

import 'support/fake_ditto.dart';

class _StockSync with CapellaStockMixin {
  _StockSync(this.fake);

  final FakeDitto fake;

  @override
  dynamic get dittoHandle => fake;

  @override
  Repository get repository => throw UnimplementedError();

  @override
  final Talker talker = Talker();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _request({int approved = 3}) => {
  '_id': 'req-1',
  'mainBranchId': 'A',
  'subBranchId': 'B',
  'branchId': 'B',
  'status': 'partiallyApproved',
  'transactionItems': [
    {
      'id': 'line-1',
      'name': 'Tea',
      'qty': 5,
      'price': 60,
      'quantityRequested': 5,
      'quantityApproved': approved,
      'variantId': 'vSrc',
    },
    {
      'id': 'line-2',
      'name': 'Sugar',
      'qty': 1,
      'price': 10,
      'quantityRequested': 1,
      'quantityApproved': 0,
      'variantId': 'vSugar',
    },
  ],
};

void main() {
  late FakeDitto ditto;
  late _StockSync sync;

  Map<String, dynamic> line(String id) =>
      (ditto.store.docs('stock_requests').single['transactionItems'] as List)
          .cast<Map>()
          .firstWhere((l) => l['id'] == id)
          .cast<String, dynamic>();

  setUp(() {
    ditto = FakeDitto();
    sync = _StockSync(ditto);
    ditto.store.seed('stock_requests', _request());
    ditto.store.seed('transaction_items', {
      '_id': 'line-1',
      'quantityApproved': 3,
    });
  });

  test('addQuantityApproved adds to the stored total', () async {
    await sync.updateStockRequestItem(
      requestId: 'req-1',
      transactionItemId: 'line-1',
      addQuantityApproved: 2,
    );

    expect(line('line-1')['quantityApproved'], 5);
    expect(line('line-2')['quantityApproved'], 0, reason: 'other lines kept');
    expect(
      ditto.store.docs('transaction_items').single['quantityApproved'],
      5,
      reason: 'the table row mirrors the new total',
    );
  });

  test('an absolute quantityApproved still overwrites', () async {
    await sync.updateStockRequestItem(
      requestId: 'req-1',
      transactionItemId: 'line-1',
      quantityApproved: 1,
    );

    expect(line('line-1')['quantityApproved'], 1);
    expect(ditto.store.docs('transaction_items').single['quantityApproved'], 1);
  });

  test('a resend under an id already sent leaves that request alone', () async {
    // The supplier already acted on req-1 (partly approved, transfer state
    // recorded). A late retry of the original send must not reset it.
    await sync.updateStockRequestFields(
      requestId: 'req-1',
      fields: {
        'receiptRequired': true,
        'destVariants': {'line-1': 'vDst'},
      },
    );
    final before = Map<String, dynamic>.from(
      ditto.store.docs('stock_requests').single,
    );
    final rowsBefore = ditto.store
        .docs('transaction_items')
        .map(Map<String, dynamic>.from)
        .toList();

    final id = await sync.createStockRequest(
      [
        TransactionItem(
          name: 'Tea',
          qty: 5,
          price: 60,
          discount: 0,
          prc: 60,
          ttCatCd: 'B',
        ),
      ],
      mainBranchId: 'A',
      subBranchId: 'B',
      requestId: 'req-1',
    );

    expect(id, 'req-1');
    final after = ditto.store.docs('stock_requests').single;
    expect(after, before, reason: 'status, quantities and transfer state kept');
    expect(after['status'], 'partiallyApproved');
    expect(
      ditto.store.docs('transaction_items').map(Map<String, dynamic>.from),
      rowsBefore,
    );
  });

  test(
    'a resend of a request nobody touched yet stores what is sent now',
    () async {
      // The first try landed but failed before linking its lines, and the
      // requester then raised Tea from 5 to 8 and changed the note.
      ditto.store.seed('stock_requests', {
        '_id': 'req-2',
        'mainBranchId': 'A',
        'subBranchId': 'B',
        'branchId': 'B',
        'status': 'pending',
        'createdAt': '2026-12-01T08:00:00.000Z',
        'orderNote': 'old note',
        'itemCounts': 1,
        'transactionItems': [
          {'id': 'line-9', 'name': 'Tea', 'qty': 5, 'quantityApproved': 0},
        ],
      });
      ditto.store.seed('transaction_items', {'_id': 'line-9'});

      final id = await sync.createStockRequest(
        [
          TransactionItem(
            id: 'line-9',
            name: 'Tea',
            qty: 8,
            price: 60,
            discount: 0,
            prc: 60,
            ttCatCd: 'B',
          ),
        ],
        mainBranchId: 'A',
        subBranchId: 'B',
        orderNote: 'new note',
        requestId: 'req-2',
      );

      expect(id, 'req-2');
      final doc = ditto.store
          .docs('stock_requests')
          .firstWhere((d) => d['_id'] == 'req-2');
      expect(doc['status'], 'pending');
      expect(doc['createdAt'], '2026-12-01T08:00:00.000Z');
      expect(doc['orderNote'], 'new note');
      final lines = (doc['transactionItems'] as List).cast<Map>();
      expect(lines.single['qty'], 8);
      expect(lines.single['quantityRequested'], 8);
      expect(lines.single['inventoryRequestId'], 'req-2');
      final row = ditto.store
          .docs('transaction_items')
          .firstWhere((d) => d['_id'] == 'line-9');
      expect(row['inventoryRequestId'], 'req-2', reason: 'the line is linked');
      expect(row['quantityRequested'], 8);
    },
  );

  test('requests() returns typed requests with their lines', () async {
    final found = await sync.requests(requestId: 'req-1');

    expect(found, hasLength(1));
    expect(found.single.subBranchId, 'B');
    expect(found.single.transactionItems, hasLength(2));
    expect(found.single.transactionItems!.first.quantityApproved, 3);
  });

  test('two-step transfer fields are read back', () async {
    await sync.updateStockRequestFields(
      requestId: 'req-1',
      fields: {
        'receiptRequired': true,
        'destVariants': {'line-1': 'vDst'},
        // Two receives of line-1, by two devices, each in its own field.
        'rc_a1': {
          'line': 'line-1',
          'received': 1,
          'lost': 1,
          'device': 'd1',
          'batch': 'b1',
          'at': '2026-12-02T09:00:00.000Z',
          'credited': true,
        },
        'rc_b2': {
          'line': 'line-1',
          'received': 1,
          'lost': 0,
          'device': 'd2',
          'batch': 'b2',
          'at': '2026-12-02T09:05:00.000Z',
          'credited': true,
        },
        'receivedAt': '2026-12-02T10:00:00.000Z',
        'receivedBy': 'u1',
        'rraOutLegs': [
          {
            'id': 'o1',
            'kind': 'out',
            'branchId': 'A',
            'sarNo': 10,
            'status': 'synced',
            'lines': [
              {
                'itemId': 'line-1',
                'variantId': 'vSrc',
                'qty': 3,
                'name': 'Tea',
              },
            ],
          },
        ],
      },
    );

    final r = (await sync.requests(requestId: 'req-1')).single;
    expect(r.receiptRequired, isTrue);
    expect(r.destVariants, {'line-1': 'vDst'});
    expect(r.receipts['line-1']!.received, 2);
    expect(r.receipts['line-1']!.lost, 1);
    expect(r.receiptClaims.map((c) => c.device), ['d1', 'd2']);
    expect(r.receivedAt, DateTime.utc(2026, 12, 2, 10));
    expect(r.receivedBy, 'u1');
    expect(r.rraOutLegs.single.sarNo, 10);
    expect(r.rraInLegs, isEmpty);
    expect(r.status, 'partiallyApproved', reason: 'other fields kept');
  });

  test('a request with none of them reads as one-step', () async {
    final r = (await sync.requests(requestId: 'req-1')).single;
    expect(r.receiptRequired, isFalse);
    expect(r.receipts, isEmpty);
    expect(r.destVariants, isEmpty);
    expect(r.rraOutLegs, isEmpty);
  });

  test('updateStockRequestFields with nothing writes nothing', () async {
    final before = ditto.store.executed.length;
    await sync.updateStockRequestFields(requestId: 'req-1', fields: const {});
    expect(ditto.store.executed.length, before);
  });

  test('stockRequestsForBranch lists both directions once each', () async {
    ditto.store.seed('stock_requests', {
      ..._request(),
      '_id': 'req-2',
      'mainBranchId': 'B',
      'subBranchId': 'C',
    });
    ditto.store.seed('stock_requests', {
      ..._request(),
      '_id': 'req-3',
      'mainBranchId': 'X',
      'subBranchId': 'Y',
    });

    final forB = await sync.stockRequestsForBranch(branchId: 'B');
    expect(forB.map((r) => r.id).toSet(), {'req-1', 'req-2'});
    expect(await sync.stockRequestsForBranch(branchId: ''), isEmpty);
  });

  test('driver handover fields are read back', () async {
    await sync.updateStockRequestFields(
      requestId: 'req-1',
      fields: {
        'driverUserId': 'driver-1',
        'driverName': 'Jean',
        'driverAssignedAt': '2026-12-02T09:00:00.000Z',
        'handoverSecret': 'c2VjcmV0',
        'pickedUpAt': '2026-12-02T09:30:00.000Z',
        'handoverAt': '2026-12-02T10:00:00.000Z',
        'handoverMethod': 'qr',
        'handedOverBy': 'driver-1',
        'driverConfirmedAt': '2026-12-02T10:00:05.000Z',
      },
    );

    final r = (await sync.requests(requestId: 'req-1')).single;
    expect(r.driverUserId, 'driver-1');
    expect(r.driverName, 'Jean');
    expect(r.handoverSecret, 'c2VjcmV0');
    expect(r.pickedUpAt, DateTime.utc(2026, 12, 2, 9, 30));
    expect(r.handoverAt, DateTime.utc(2026, 12, 2, 10));
    expect(r.handoverMethod, 'qr');
    expect(r.handedOverBy, 'driver-1');
    expect(r.driverConfirmedAt, isNotNull);
    expect(r.handoverOverrideBy, isNull);
  });
}
