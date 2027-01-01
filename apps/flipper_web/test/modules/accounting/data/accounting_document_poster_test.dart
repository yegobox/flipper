import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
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
  uuid: 'uuid-7',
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

  group('a deleted document', () {
    late FakeAccountingLedgerRepository ledger;
    late DocumentJournalPoster poster;

    setUp(() {
      ledger = FakeAccountingLedgerRepository();
      poster = DocumentJournalPoster(ledger, defaultChartOfAccountsSeed);
    });

    Future<void> delete(
      AccountingDocument doc, {
      DocKind kind = DocKind.invoice,
    }) => poster.deleteDocument(businessId: 'biz', kind: kind, doc: doc);

    /// A payment as the ledger has it, under [key].
    Future<void> paid(String key, {String ref = 'RCT-INV-7'}) =>
        ledger.createJournalEntry(
          businessId: 'biz',
          transactionId: key,
          entry: JournalEntry(
            id: 'JE-9',
            date: '2 Oct 2026',
            memo: 'Payment received — Globex',
            ref: ref,
            status: JournalStatus.posted,
            src: 'Invoice',
            lines: const [],
          ),
        );

    for (final kind in DocKind.values) {
      test(
        '${kind.name}: a new one with its number gets its own entry',
        () async {
          Future<void> post(AccountingDocument doc) => kind == DocKind.invoice
              ? poster.postInvoiceSent(businessId: 'biz', doc: doc)
              : poster.postBillRecorded(businessId: 'biz', doc: doc);
          await post(_doc);
          await delete(_doc, kind: kind);
          expect(ledger.entries.single.lines, isEmpty);
          expect(ledger.deletedDocuments, ['uuid-7']);

          await post(_doc);
          expect(ledger.entries, hasLength(2));
          expect(
            ledger.entries.last.lines.fold(0, (sum, l) => sum + l.dr),
            11800,
          );
        },
      );
    }

    for (final (name, doc) in [
      ('paid', _doc.copyWith(status: DocStatus.paid)),
      ('part paid', _doc.copyWith(amountPaid: 5000)),
    ]) {
      test('is refused when $name', () async {
        await poster.postInvoiceSent(businessId: 'biz', doc: _doc);
        await expectLater(
          delete(doc),
          throwsA(isA<DocumentHasPaymentsException>()),
        );
        expect(ledger.entries.single.lines, isNotEmpty);
      });
    }

    test('is refused when only the ledger knows of a payment', () async {
      await paid('INV-7-pay-1764000000000');
      await expectLater(
        delete(_doc),
        throwsA(isA<DocumentHasPaymentsException>()),
      );
    });

    test('of a bill, by the payment that names its id', () async {
      final bill = _doc.copyWith(id: 'BILL-7', uuid: 'biz_bill_BILL-7');
      // Another supplier's bill has the same number.
      await paid('biz_bill_purchase-1-pay-a', ref: 'PAY-BILL-7');
      await poster.postBillRecorded(businessId: 'biz', doc: bill);
      await delete(bill, kind: DocKind.bill);
      await paid('biz_bill_BILL-7-pay-b', ref: 'PAY-BILL-7');
      await expectLater(
        delete(bill, kind: DocKind.bill),
        throwsA(isA<DocumentHasPaymentsException>()),
      );
    });
  });
}
