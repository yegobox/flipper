import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/views/desktop/aging_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/modules/accounting/widgets/v3_doc_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

const _invoice = AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.sent,
  lines: [DocLine(desc: 'Rice', qty: 2, price: 10000)],
  uuid: 'inv-uuid-7',
);

/// Recorded by a purchase, which posted it to the ledger itself.
const _purchaseBill = AccountingDocument(
  id: 'BILL-4',
  who: 'Initech',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.sent,
  lines: [DocLine(desc: 'Sugar', qty: 1, price: 5000)],
  uuid: 'bill-uuid-4',
  purchaseId: 'purchase-1',
);

class _LedgerDown extends FakeAccountingLedgerRepository {
  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  }) async => throw StateError('ledger down');
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    BillingUiState? ui,
    FakeAccountingLedgerRepository? ledger,
  }) => pumpBooks(
    tester,
    child,
    overrides: [
      accountingInvoicesProvider.overrideWithValue(const [_invoice]),
      accountingBillsProvider.overrideWithValue(const [_purchaseBill]),
      accountingCustomersProvider.overrideWithValue(const []),
      accountingSuppliersProvider.overrideWithValue(const []),
      accountingDocumentsRepositoryProvider.overrideWithValue(
        FakeAccountingDocumentsRepository(documents: [_invoice, _purchaseBill]),
      ),
      accountingLedgerRepositoryProvider.overrideWithValue(
        ledger ?? FakeAccountingLedgerRepository(),
      ),
      booksVatPositionProvider.overrideWith((ref) async => null),
      billingUiProvider.overrideWith((ref) => ui),
    ],
  );

  group('Saving a document', () {
    Future<void> save(
      WidgetTester tester,
      DocKind kind,
      AccountingDocument doc,
      String mode,
    ) async {
      await pump(
        tester,
        const AccountingBillingPanelHost(),
        ui: BillingUiState(kind: kind, editingNew: true),
      );
      tester
          .widget<DocEditorPanel>(find.byType(DocEditorPanel))
          .onSaved(doc, mode);
      await tester.pumpAndSettle();
    }

    const fresh = AccountingDocument(
      id: 'NEW-1',
      who: 'Hooli',
      date: '2 Oct 2026',
      due: '31 Oct 2026',
      status: DocStatus.sent,
      lines: [DocLine(desc: 'Rice', qty: 1, price: 1000)],
    );

    testWidgets('a number already in use is refused and stays open', (
      tester,
    ) async {
      await save(
        tester,
        DocKind.invoice,
        const AccountingDocument(
          id: 'INV-7',
          who: 'Hooli',
          date: '2 Oct 2026',
          due: '31 Oct 2026',
          status: DocStatus.sent,
          lines: [],
        ),
        'send',
      );
      expectMessage(
        tester,
        booksEn.booksDocAlreadyExists('INV-7'),
        detail: booksEn.booksUseAnotherNumber,
        tone: FlipperMessageTone.warning,
      );
      expect(find.byType(DocEditorPanel), findsOneWidget);
    });

    testWidgets('a draft', (tester) async {
      await save(tester, DocKind.invoice, fresh, 'draft');
      expectMessage(tester, booksEn.booksDraftSaved, detail: 'NEW-1');
    });

    testWidgets('an invoice sent', (tester) async {
      await save(tester, DocKind.invoice, fresh, 'send');
      expectMessage(tester, booksEn.booksInvoiceSentPosted, detail: 'Hooli');
    });

    testWidgets('a bill recorded', (tester) async {
      await save(tester, DocKind.bill, fresh, 'send');
      expectMessage(tester, booksEn.booksBillRecordedPosted, detail: 'Hooli');
    });

    testWidgets('a bill its purchase already posted', (tester) async {
      await save(tester, DocKind.bill, _purchaseBill, 'send');
      expectMessage(tester, booksEn.booksBillSaved, detail: 'BILL-4');
    });
  });

  group('Payments', () {
    testWidgets('an invoice marked paid', (tester) async {
      await pump(
        tester,
        const AccountingBillingPanelHost(),
        ui: const BillingUiState(kind: DocKind.invoice, paying: _invoice),
      );
      tester
          .widget<PaymentModalPanel>(find.byType(PaymentModalPanel))
          .onPaid(_invoice);
      await tester.pumpAndSettle();
      expectMessage(tester, booksEn.booksPaymentRecorded, detail: 'INV-7');
    });

    testWidgets('a payment the ledger refuses keeps the panel', (tester) async {
      await pump(
        tester,
        const AccountingBillingPanelHost(),
        ui: const BillingUiState(kind: DocKind.invoice, paying: _invoice),
        ledger: _LedgerDown(),
      );
      await tapAndSettle(tester, find.text(booksEn.booksRecordPayment).last);
      expectMessage(
        tester,
        booksEn.booksPaymentFailed,
        detail: 'ledger down',
        tone: FlipperMessageTone.error,
      );
      expect(find.byType(PaymentModalPanel), findsOneWidget);
    });
  });

  testWidgets('PDF from the preview', (tester) async {
    await pump(
      tester,
      const AccountingBillingPanelHost(),
      ui: const BillingUiState(kind: DocKind.invoice, preview: _invoice),
    );
    await tapAndSettle(tester, find.text('PDF'));
    expectMessage(
      tester,
      booksEn.booksGeneratingPdf,
      detail: 'INV-7',
      icon: Icons.download_outlined,
    );
  });

  group('Invoice list', () {
    Future<void> rowAction(WidgetTester tester, String label) async {
      await pump(tester, const AccountingInvoicesView());
      await tapAndSettle(tester, find.byType(PopupMenuButton<String>).last);
      await tapAndSettle(tester, find.text(label).last);
    }

    testWidgets('a reminder', (tester) async {
      await rowAction(tester, booksEn.booksSendReminder);
      expectMessage(tester, booksEn.booksReminderSent, detail: 'Globex');
    });

    testWidgets('a deleted invoice', (tester) async {
      await rowAction(tester, booksEn.delete);
      expectMessage(tester, booksEn.booksDeleted, detail: 'INV-7');
    });

    for (final (label, title) in [
      (booksEn.booksExcelWorkbook, booksEn.booksExportingExcel),
      (booksEn.booksPdfSummary, booksEn.booksGeneratingPdf),
    ]) {
      testWidgets('export: $label', (tester) async {
        await pump(tester, const AccountingInvoicesView());
        await tapAndSettle(tester, find.byType(PopupMenuButton<String>).first);
        await tapAndSettle(tester, find.text(label).last);
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text(title),
          ),
          findsOneWidget,
        );
      });
    }
  });

  for (final (kind, button, title, tone) in [
    (
      'ar',
      booksEn.booksSendReminders,
      booksEn.booksRemindersSent,
      FlipperMessageTone.success,
    ),
    (
      'ap',
      booksEn.booksSchedulePayment,
      booksEn.booksPaymentScheduled,
      FlipperMessageTone.info,
    ),
  ]) {
    testWidgets('aging $kind: the button and a row', (tester) async {
      const rows = [
        AgingRow(
          name: 'Globex',
          inv: 'INV-7',
          current: 23600,
          d30: 0,
          d60: 0,
          d90: 0,
        ),
      ];
      await pumpBooks(
        tester,
        AccountingAgingView(kind: kind, onNewEntry: () {}),
        overrides: [
          accountingArAgingProvider.overrideWithValue(rows),
          accountingApAgingProvider.overrideWithValue(rows),
        ],
      );
      await tapAndSettle(tester, find.text(button));
      expectMessage(tester, title, tone: tone);

      await tapAndSettle(tester, find.text('Globex').first);
      expectMessage(
        tester,
        booksEn.booksStatementOfAccount,
        detail: 'Globex',
        icon: kind == 'ar' ? Icons.north_east : Icons.south_west,
      );
    });
  }
}
