import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_request_id.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a caller\'s own id is kept, so a retry lands on the same request', () {
    expect(stockRequestId('req-draft-1'), 'req-draft-1');
  });

  test('with no id, each request gets a fresh one', () {
    final a = stockRequestId(null);
    final b = stockRequestId(null);
    expect(a, isNotEmpty);
    expect(a, isNot(b));
  });

  group('stockRequestUntouched', () {
    InventoryRequest request(
      String status, {
      int approved = 0,
      int shipped = 0,
    }) => InventoryRequest(
      id: 'r',
      mainBranchId: 'A',
      subBranchId: 'B',
      branchId: 'B',
      status: status,
      transactionItems: [
        TransactionItem(
          name: 'Tea',
          qty: 5,
          price: 60,
          discount: 0,
          prc: 60,
          ttCatCd: 'B',
          quantityApproved: approved,
          quantityShipped: shipped,
        ),
      ],
    );

    test('a pending request with nothing approved is untouched', () {
      expect(stockRequestUntouched(request('pending')), isTrue);
    });

    test('any supplier progress counts as touched', () {
      expect(stockRequestUntouched(request('partiallyApproved')), isFalse);
      expect(stockRequestUntouched(request('pending', approved: 1)), isFalse);
      expect(stockRequestUntouched(request('pending', shipped: 1)), isFalse);
    });
  });

  test('line docs carry the request id and the requested quantity', () {
    final docs = stockRequestLineDocs([
      TransactionItem(
        id: 'l1',
        name: 'Tea',
        qty: 8,
        price: 60,
        discount: 0,
        prc: 60,
        ttCatCd: 'B',
      ),
    ], 'req-1');
    expect(docs.single['id'], 'l1');
    expect(docs.single['quantityRequested'], 8);
    expect(docs.single['quantityApproved'], 0);
    expect(docs.single['inventoryRequestId'], 'req-1');
  });
}
