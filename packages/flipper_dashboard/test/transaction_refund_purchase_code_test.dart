import 'package:flipper_dashboard/services/sale_exchange_service.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:talker_flutter/talker_flutter.dart';

// flutter test test/transaction_refund_purchase_code_test.dart
//
// Refunds and "Print copy" of a sale to a TIN ask for the buyer's purchase
// code, unless the branch's server-owned `ebms.purchase_code_required` is off.

ITransaction _sale({String? customerTin, bool? purchaseCodeSkipped}) =>
    ITransaction(
      id: 'txn-1',
      branchId: 'b1',
      agentId: 'agent-1',
      status: 'completed',
      transactionType: 'sale',
      paymentType: 'CASH',
      cashReceived: 3000,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 12, 2),
      isIncome: true,
      isExpense: false,
      subTotal: 3000,
      customerTin: customerTin,
      purchaseCodeSkipped: purchaseCodeSkipped,
    );

class _NoExchanges extends SaleExchangeService {
  @override
  Future<bool> hasExchanges(ITransaction original) async => false;
}

TransactionRefundService _service({
  required bool required,
  bool ebmWillSign = true,
}) => TransactionRefundService(
  talker: Talker(),
  exchange: _NoExchanges(),
  purchaseCodeRequired: () async => required,
  ebmWillSign: () async => ebmWillSign,
);

void main() {
  test('a TIN sale asks for the code while the branch requires it', () async {
    expect(
      await _service(
        required: true,
      ).needsPurchaseCodeFor(_sale(customerTin: '999941411')),
      isTrue,
    );
  });

  test('a TIN sale never asks once the branch turned it off', () async {
    expect(
      await _service(
        required: false,
      ).needsPurchaseCodeFor(_sale(customerTin: '999941411')),
      isFalse,
    );
  });

  test(
    'a refund follows how the sale was signed, not the branch today',
    () async {
      // Sold receipt-only; the branch has since turned the code back on.
      expect(
        await _service(required: true).needsPurchaseCodeFor(
          _sale(customerTin: '999941411', purchaseCodeSkipped: true),
        ),
        isFalse,
      );
      // Sold with the code; the branch has since turned it off.
      expect(
        await _service(required: false).needsPurchaseCodeFor(
          _sale(customerTin: '999941411', purchaseCodeSkipped: false),
        ),
        isTrue,
      );
    },
  );

  test('a phone saved as the TIN never asks', () async {
    // Field report: the customer's TIN field held her phone, 783054874.
    expect(
      await _service(
        required: true,
      ).needsPurchaseCodeFor(_sale(customerTin: '783054874')),
      isFalse,
    );
    expect(
      await _service(required: true).needsPurchaseCodeFor(
        _sale(customerTin: '783054874', purchaseCodeSkipped: false),
      ),
      isFalse,
    );
  });

  test('a training sale never asks, even with a TIN on it', () async {
    final training = _sale(customerTin: '999941411')..receiptType = 'TS';
    expect(
      await _service(required: true).needsPurchaseCodeFor(training),
      isFalse,
    );
    training.purchaseCodeSkipped = false;
    expect(
      await _service(required: true).needsPurchaseCodeFor(training),
      isFalse,
    );
  });

  test('never asks when EBM will not sign the refund', () async {
    // Pay skips the code when EBM won't sign; the refund and copy match it.
    expect(
      await _service(
        required: true,
        ebmWillSign: false,
      ).needsPurchaseCodeFor(_sale(customerTin: '999941411')),
      isFalse,
    );
    expect(
      await _service(required: true, ebmWillSign: false).needsPurchaseCodeFor(
        _sale(customerTin: '999941411', purchaseCodeSkipped: false),
      ),
      isFalse,
    );
  });

  test('a signing state the caller settled wins over the lookup', () async {
    // The lookup maps any failure to "won't sign"; the RRA refund path
    // already knows it signs, so the code is still asked for.
    expect(
      await _service(required: true, ebmWillSign: false).needsPurchaseCodeFor(
        _sale(customerTin: '999941411'),
        ebmWillSign: true,
      ),
      isTrue,
    );
  });

  test(
    'an RRA refund asks for the code even if the signing lookup failed',
    () async {
      final sale = _sale(customerTin: '999941411')
        ..status = 'completed'
        ..receiptType = 'NS';
      var asked = false;
      await expectLater(
        _service(required: true, ebmWillSign: false).execute(
          request: TransactionRefundRequest(
            transaction: sale,
            refundAmount: 3000,
            reason: '05',
            method: 'CASH',
          ),
          ebmOn: true,
          requestPurchaseCode: () async {
            asked = true;
            return false;
          },
        ),
        throwsA(
          isA<TransactionRefundException>().having(
            (e) => e.message,
            'message',
            FlipperL10n.current.refundPurchaseCodeRequired,
          ),
        ),
      );
      expect(asked, isTrue);
    },
  );

  test('no TIN never asks, whatever the branch says', () async {
    for (final tin in [null, '', '  ']) {
      expect(
        await _service(
          required: true,
        ).needsPurchaseCodeFor(_sale(customerTin: tin)),
        isFalse,
      );
    }
  });
}
