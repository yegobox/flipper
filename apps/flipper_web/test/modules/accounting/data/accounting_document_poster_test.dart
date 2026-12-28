import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_poster.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/fake_accounting_ledger_repository.dart';

const _doc = AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.sent,
  lines: [DocLine(desc: 'Rice', qty: 1, price: 10000)],
);

/// Stops the first time an entry is posted.
class _StopsOnce extends FakeAccountingLedgerRepository {
  final posted = <String>[];
  bool _stopped = false;

  @override
  Future<bool> postJournalEntry({
    required String businessId,
    required String entryId,
    bool onlyIfPending = false,
  }) async {
    if (!_stopped) {
      _stopped = true;
      throw StateError('stopped');
    }
    posted.add(entryId);
    return true;
  }
}

void main() {
  group('a payment', () {
    for (final invoice in [true, false]) {
      test('of ${invoice ? 'an invoice' : 'a bill'} posts once', () async {
        final ledger = FakeAccountingLedgerRepository();
        final poster = DocumentJournalPoster(
          ledger,
          defaultChartOfAccountsSeed,
        );
        Future<void> pay(AccountingDocument doc) => invoice
            ? poster.postInvoicePayment(
                businessId: 'biz',
                doc: doc,
                paymentAccount: '1020',
                amount: 5000,
              )
            : poster.postBillPayment(
                businessId: 'biz',
                doc: doc,
                paymentAccount: '1020',
                amount: 5000,
              );

        await pay(_doc);
        await pay(_doc);
        expect(ledger.entries.map((e) => e.uuid), ['je_biz_INV-7_pay_0_5000']);

        // The next instalment of the same amount is another payment.
        await pay(_doc.copyWith(amountPaid: 5000));
        expect(ledger.entries, hasLength(2));
      });
    }
  });

  test('a payment that stopped before it was posted is posted when tried '
      'again', () async {
    final ledger = _StopsOnce();
    Future<void> pay() =>
        DocumentJournalPoster(
          ledger,
          defaultChartOfAccountsSeed,
        ).postInvoicePayment(
          businessId: 'biz',
          doc: _doc,
          paymentAccount: '1020',
          amount: 5000,
        );
    await expectLater(pay(), throwsStateError);
    await pay();
    expect(ledger.entries, hasLength(1));
    expect(ledger.posted, ['je_biz_INV-7_pay_0_5000']);
  });

  group('what is paid', () {
    (int, int, int) paid(
      AccountingDocument? doc, {
      required int total,
      int received = 0,
    }) {
      final b = docPaid(doc, total: total, received: received);
      return (b.paidUpfront, b.paidLater, b.balance);
    }

    test('on a new document is nothing', () {
      expect(paid(null, total: 11800), (0, 0, 11800));
    });

    test('grows with a payment, apart from what was paid upfront', () {
      final doc = _doc.copyWith(amountPaid: 3000, paidUpfront: 1000);
      expect(paid(doc, total: 11800, received: 800), (1000, 2800, 8000));
    });

    test('is all of it when it was marked paid without an amount', () {
      final doc = _doc.copyWith(status: DocStatus.paid);
      expect(paid(doc, total: 23600), (11800, 0, 11800));
    });
  });
}
