import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter_test/flutter_test.dart';

TransactionItem _line(String id, {int requested = 5, int approved = 5}) =>
    TransactionItem(
      id: id,
      name: id,
      qty: requested,
      price: 1,
      discount: 0,
      prc: 1,
      ttCatCd: 'B',
      quantityRequested: requested,
      quantityApproved: approved,
    );

InventoryRequest _request({
  bool? receiptRequired = true,
  List<TransactionItem>? items,
  Map<String, TransferLineReceipt>? receipts,
}) => InventoryRequest(
  id: 'r',
  branchId: 'B',
  receiptRequired: receiptRequired,
  transactionItems: items ?? [_line('a'), _line('b', approved: 2)],
  receipts: receipts,
);

void main() {
  test('shortRequestReference is the first 5 characters, in capitals', () {
    expect(
      shortRequestReference('8f4c2a1b-7d3e-4c55-9a10-2b6f0c9d1e77'),
      '8F4C2',
    );
    expect(shortRequestReference('r-1'), 'R-1');
  });

  group('transferOutstanding', () {
    test('sent minus received minus lost', () {
      final r = _request(
        receipts: {'a': const TransferLineReceipt(received: 3, lost: 1)},
      );
      expect(transferOutstanding(r, r.transactionItems![0]), 1);
      expect(transferOutstanding(r, r.transactionItems![1]), 2);
    });

    test('a request from before the receive step has nothing outstanding', () {
      final r = _request(receiptRequired: false);
      expect(transferOutstanding(r, r.transactionItems![0]), 0);
      expect(isTransferInTransit(r), isFalse);
    });

    test('never negative', () {
      final r = _request(
        receipts: {'a': const TransferLineReceipt(received: 9)},
      );
      expect(transferOutstanding(r, r.transactionItems![0]), 0);
    });
  });

  group('isTransferFullyReceived', () {
    test('needs every line fully sent and accounted for', () {
      final partlySent = _request(
        receipts: {
          'a': const TransferLineReceipt(received: 5),
          'b': const TransferLineReceipt(received: 2),
        },
      );
      expect(isTransferInTransit(partlySent), isFalse);
      expect(isTransferFullyReceived(partlySent), isFalse, reason: 'b: 2/5');

      final done = _request(
        items: [_line('a'), _line('b')],
        receipts: {
          'a': const TransferLineReceipt(received: 4, lost: 1),
          'b': const TransferLineReceipt(received: 5),
        },
      );
      expect(isTransferFullyReceived(done), isTrue);
      expect(transferLostUnits(done), 1);
      expect(transferReceivedUnits(done), 9);
    });

    test('not for old one-step or empty requests', () {
      expect(
        isTransferFullyReceived(_request(receiptRequired: false)),
        isFalse,
      );
      expect(isTransferFullyReceived(_request(items: [])), isFalse);
    });
  });

  group('usesTransferReceiptStep', () {
    test('new requests and requests already in it', () {
      expect(
        usesTransferReceiptStep(
          _request(receiptRequired: false, items: [_line('a', approved: 0)]),
        ),
        isTrue,
      );
      expect(usesTransferReceiptStep(_request()), isTrue);
    });

    test('an old half-approved request finishes the one-step way', () {
      expect(
        usesTransferReceiptStep(
          _request(receiptRequired: false, items: [_line('a', approved: 2)]),
        ),
        isFalse,
      );
    });
  });

  group('stored shapes', () {
    test('receipts and legs round-trip and skip bad entries', () {
      final receipts = TransferLineReceipt.parseAll({
        'a': const TransferLineReceipt(
          received: 2,
          lost: 1,
          destVariantId: 'vd',
        ).toMap(),
        'bad': 'nope',
      });
      expect(receipts.keys, ['a']);
      expect(receipts['a']!.lost, 1);
      expect(receipts['a']!.destVariantId, 'vd');
      expect(TransferLineReceipt.parseAll(null), isEmpty);

      final leg = TransferRraLeg(
        id: 'l',
        kind: TransferRraLeg.inKind,
        branchId: 'B',
        sarNo: 7,
        orgSarNo: 3,
        status: TransferRraLeg.failed,
        error: 'down',
        attemptedAt: DateTime.utc(2026, 12, 2),
        lines: const [
          TransferRraLegLine(itemId: 'a', variantId: 'v', qty: 2, name: 'A'),
        ],
      );
      final back = TransferRraLeg.parseAll([leg.toMap(), 'junk']).single;
      expect(back.kind, TransferRraLeg.inKind);
      expect(back.sarNo, 7);
      expect(back.orgSarNo, 3);
      expect(back.error, 'down');
      expect(back.attemptedAt, DateTime.utc(2026, 12, 2));
      expect(back.lines.single.qty, 2);
      expect(back.copyWith(status: TransferRraLeg.synced).error, isNull);
      expect(TransferRraLeg.parseAll(null), isEmpty);
    });

    test('copyWithReceipts swaps only the receipts', () {
      final r = _request();
      final next = r.copyWithReceipts({
        'a': const TransferLineReceipt(received: 1),
      });
      expect(next.receipts.keys, ['a']);
      expect(r.receipts, isEmpty);
      expect(next.receiptRequired, isTrue);
    });
  });

  group('transferDisplayStatus', () {
    test('in transit while anything is on the road', () {
      expect(transferDisplayStatus(_request()), RequestStatus.inTransit);
    });

    test('otherwise the stored status, pending when unset', () {
      final received = _request(
        items: [_line('a')],
        receipts: {'a': const TransferLineReceipt(received: 5)},
      )..status = RequestStatus.fulfilled;
      expect(transferDisplayStatus(received), RequestStatus.fulfilled);
      expect(
        transferDisplayStatus(_request(receiptRequired: false)),
        RequestStatus.pending,
      );
    });
  });

  group('stockRequestStatusClause', () {
    test('all adds nothing; a stored status binds :status', () {
      expect(stockRequestStatusClause('all'), '');
      expect(
        stockRequestStatusClause(RequestStatus.approved),
        ' AND status = :status',
      );
    });

    test('in transit = two-step and sent', () {
      final clause = stockRequestStatusClause(RequestStatus.inTransit);
      expect(clause, contains('receiptRequired = true'));
      expect(clause, contains("status = 'approved'"));
      expect(clause, contains("status = 'partiallyApproved'"));
      expect(clause, isNot(contains(':status')));
    });

    test('pending widens per list', () {
      final report = stockRequestStatusClause(RequestStatus.pending);
      expect(report, contains("status = 'pending'"));
      expect(report, contains("status = 'processing'"));
      expect(report, isNot(contains('partiallyApproved')));
      expect(report, isNot(contains('receiptRequired')));

      final sender = stockRequestStatusClause(
        RequestStatus.pending,
        openIncludesPartial: true,
      );
      expect(sender, contains("status = 'partiallyApproved'"));
      expect(sender, isNot(contains('receiptRequired')));

      final requester = stockRequestStatusClause(
        RequestStatus.pending,
        openIncludesPartial: true,
        openIncludesInTransit: true,
      );
      expect(
        requester,
        contains("(status = 'approved' AND receiptRequired = true)"),
      );
      expect(
        '('.allMatches(requester).length,
        ')'.allMatches(requester).length,
      );
    });
  });

  group('receipt claims', () {
    Map<String, dynamic> claim(
      String device,
      int received,
      DateTime at, {
      int lost = 0,
      bool voided = false,
      String line = 'a',
    }) => {
      'line': line,
      'received': received,
      'lost': lost,
      'device': device,
      'batch': 'b',
      'at': at.toIso8601String(),
      'credited': true,
      'voided': voided,
    };

    InventoryRequest withClaims(Map<String, dynamic> fields) =>
        InventoryRequest(
          id: 'r',
          branchId: 'B',
          transactionItems: [_line('a', approved: 5)],
        )..readTransferFields({'receiptRequired': true, ...fields});

    test('each claim is its own field; voided ones do not count', () {
      final r = withClaims({
        'rc_1': claim('d1', 2, DateTime.utc(2026, 12, 2, 9), lost: 1),
        'rc_2': claim('d2', 1, DateTime.utc(2026, 12, 2, 10)),
        'rc_3': claim('d3', 4, DateTime.utc(2026, 12, 2, 11), voided: true),
        'rc_junk': 'not a claim',
        'other': {'line': 'a'},
      });
      expect(r.receiptClaims.map((c) => c.id), ['1', '2', '3']);
      expect(r.receipts['a']!.received, 3);
      expect(r.receipts['a']!.lost, 1);
      expect(transferOutstanding(r, r.transactionItems!.single), 1);
    });

    test('the later claim for units already received is the duplicate', () {
      final r = withClaims({
        'rc_late': claim('d2', 5, DateTime.utc(2026, 12, 2, 10, 1)),
        'rc_early': claim('d1', 5, DateTime.utc(2026, 12, 2, 10)),
      });
      final dups = duplicateTransferClaims(r);
      expect(dups.single.id, 'late');
      expect(transferOutstanding(r, r.transactionItems!.single), 0);
    });

    test('same time: the lower id wins, on every device', () {
      final at = DateTime.utc(2026, 12, 2, 10);
      final r = withClaims({
        'rc_b': claim('d2', 5, at),
        'rc_a': claim('d1', 5, at),
      });
      expect(duplicateTransferClaims(r).single.id, 'b');
    });

    test('claims that fit are not duplicates', () {
      final r = withClaims({
        'rc_1': claim('d1', 2, DateTime.utc(2026, 12, 2, 9)),
        'rc_2': claim('d2', 3, DateTime.utc(2026, 12, 2, 10)),
      });
      expect(duplicateTransferClaims(r), isEmpty);
    });

    test('a claim round-trips through its field', () {
      final c = TransferReceiptClaim(
        id: 'abc',
        lineId: 'a',
        received: 2,
        lost: 1,
        device: 'd1',
        batch: 'b1',
        at: DateTime.utc(2026, 12, 2),
        destVariantId: 'v',
      );
      expect(c.field, 'rc_abc');
      final back = TransferReceiptClaim.fromField(c.field, c.toMap())!;
      expect(back.received, 2);
      expect(back.destVariantId, 'v');
      expect(back.copyWith(credited: true).credited, isTrue);
      expect(TransferReceiptClaim.fromField('rc_x', {'received': 1}), isNull);

      // A new claim is unlinked and has nothing to settle in RRA.
      expect(back.linked, isFalse);
      expect(back.rraSettled, isTrue);
      final taken = TransferReceiptClaim.fromField(
        c.field,
        c
            .copyWith(
              credited: true,
              stockId: 's1',
              linked: true,
              voided: true,
              rraSettled: false,
            )
            .toMap(),
      )!;
      expect(taken.stockId, 's1');
      expect(taken.linked, isTrue);
      expect(taken.rraSettled, isFalse);

      // Claims saved before `linked` existed were linked with their credit.
      final legacy = Map<String, dynamic>.from(c.toMap())..remove('linked');
      expect(TransferReceiptClaim.fromField(c.field, legacy)!.linked, isTrue);
    });

    test('a posting leg holds a lease for a while', () {
      final now = DateTime.utc(2026, 12, 2, 10);
      final leg = TransferRraLeg(
        id: 'l',
        kind: TransferRraLeg.inKind,
        branchId: 'B',
        sarNo: 1,
        lines: const [],
        status: TransferRraLeg.posting,
        attemptedAt: now,
      );
      expect(leg.isLeased(now.add(const Duration(seconds: 30))), isTrue);
      expect(leg.isLeased(now.add(const Duration(minutes: 3))), isFalse);
      expect(
        leg.copyWith(status: TransferRraLeg.failed).isLeased(now),
        isFalse,
      );
    });
  });

  group('matchesTransferTab', () {
    InventoryRequest req({
      required String status,
      required int approved,
      Map<String, TransferLineReceipt>? receipts,
    }) => InventoryRequest(
      id: 'r',
      branchId: 'B',
      status: status,
      receiptRequired: true,
      transactionItems: [_line('a', approved: approved)],
      receipts: receipts,
    );

    test(
      'a partly sent request whose sent units arrived is not in transit',
      () {
        final r = req(
          status: RequestStatus.partiallyApproved,
          approved: 2,
          receipts: {'a': const TransferLineReceipt(received: 2)},
        );
        expect(matchesTransferTab(r, RequestStatus.inTransit), isFalse);
        expect(matchesTransferTab(r, RequestStatus.partiallyApproved), isTrue);
      },
    );

    test('an approved transfer on the road shows under In transit only', () {
      final r = req(status: RequestStatus.approved, approved: 5);
      expect(matchesTransferTab(r, RequestStatus.inTransit), isTrue);
      expect(matchesTransferTab(r, RequestStatus.approved), isFalse);
    });

    test('received: under its stored status, not In transit', () {
      final r = req(
        status: RequestStatus.fulfilled,
        approved: 5,
        receipts: {'a': const TransferLineReceipt(received: 5)},
      );
      expect(matchesTransferTab(r, RequestStatus.fulfilled), isTrue);
      expect(matchesTransferTab(r, RequestStatus.inTransit), isFalse);
    });

    test('all and the open (pending) list do not filter further', () {
      final r = req(status: RequestStatus.approved, approved: 5);
      expect(matchesTransferTab(r, 'all'), isTrue);
      expect(matchesTransferTab(r, RequestStatus.pending), isTrue);
    });
  });

  test('tabs settled after the query fetch extra rows', () {
    expect(transferTabFetchLimit('all', 50), 50);
    expect(transferTabFetchLimit(RequestStatus.pending, 50), 50);
    expect(transferTabFetchLimit(RequestStatus.approved, 50), 200);
    expect(transferTabFetchLimit(RequestStatus.inTransit, 50), 200);
  });
}
