import 'dart:async';

import 'package:flipper_accounting/bill_payments.dart' show BillBalance;
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/modules/accounting/widgets/v3_doc_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

/// 11,800 with VAT when [price] is 10,000.
AccountingDocument _doc({
  int price = 10000,
  DocStatus status = DocStatus.sent,
}) => AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: status,
  lines: [DocLine(desc: 'Rice', qty: 1, price: price)],
);

class _ClosedMonth extends FakeAccountingLedgerRepository {
  @override
  Future<void> reviseJournalEntry({
    required String businessId,
    required String entryId,
    required String memo,
    required List<JournalLine> lines,
    bool totalOnly = false,
  }) async => throw ClosedPeriodException(DateTime(2026, 10, 1));
}

class _SlowLedger extends FakeAccountingLedgerRepository {
  Completer<void>? wait;

  @override
  Future<void> ensureSeeded({required String businessId}) async => wait?.future;
}

/// Takes a new document, then fails [failures] saves.
class _DocumentsDown extends FakeAccountingDocumentsRepository {
  int failures = 0;

  @override
  Future<void> upsertDocument({
    required String businessId,
    required DocKind kind,
    required AccountingDocument doc,
    BillBalance? paid,
  }) async {
    if (failures-- > 0) throw StateError('store closed');
    await super.upsertDocument(
      businessId: businessId,
      kind: kind,
      doc: doc,
      paid: paid,
    );
  }
}

/// Books' billing screens over one set of documents and one ledger, as they
/// stay between two visits.
class _Books {
  _Books(
    this.tester, {
    this.kind = DocKind.invoice,
    FakeAccountingLedgerRepository? ledger,
  }) : ledger = ledger ?? FakeAccountingLedgerRepository();

  final WidgetTester tester;
  final DocKind kind;
  final FakeAccountingLedgerRepository ledger;
  final documents = _DocumentsDown();

  AccountingDocument get stored => documents.document('INV-7');

  int get total =>
      ledger.entries.first.lines.fold(0, (sum, line) => sum + line.dr);

  Future<void> open(BillingUiState ui, {List<AccountingDocument>? docs}) async {
    await tester.pumpWidget(const SizedBox());
    await pumpBooks(
      tester,
      const AccountingBillingPanelHost(),
      overrides: [
        accountingInvoicesProvider.overrideWithValue(docs ?? const []),
        accountingBillsProvider.overrideWithValue(docs ?? const []),
        accountingCustomersProvider.overrideWithValue(const []),
        accountingSuppliersProvider.overrideWithValue(const []),
        accountingDocumentsRepositoryProvider.overrideWithValue(documents),
        accountingLedgerRepositoryProvider.overrideWithValue(ledger),
        booksVatPositionProvider.overrideWith((ref) async => null),
        billingUiProvider.overrideWith((ref) => ui),
      ],
    );
  }

  Future<void> save(AccountingDocument doc, {AccountingDocument? over}) async {
    await open(
      BillingUiState(kind: kind, editing: over, editingNew: over == null),
      docs: [?over],
    );
    tester
        .widget<DocEditorPanel>(find.byType(DocEditorPanel))
        .onSaved(over == null ? doc : doc.copyWith(uuid: over.uuid), 'send');
    await tester.pumpAndSettle();
  }

  Future<void> pay({int? amount}) async {
    await open(
      BillingUiState(kind: kind, paying: stored),
      docs: [stored],
    );
    if (amount != null) {
      await tester.enterText(find.byType(TextFormField), '$amount');
      await tester.pump();
    }
    await tapAndSettle(tester, find.text(_payLabel).last);
  }

  String get _payLabel => kind == DocKind.invoice
      ? booksEn.booksRecordPayment
      : booksEn.booksPayBill;
}

void main() {
  for (final kind in DocKind.values) {
    testWidgets('editing a posted ${kind.name} corrects its entry', (
      tester,
    ) async {
      final books = _Books(tester, kind: kind);
      await books.save(_doc());
      expect(books.total, 11800);

      await books.save(_doc(price: 20000), over: books.stored);
      expect(books.ledger.entries, hasLength(1));
      expect(books.total, 23600);
      expect(books.stored.total, 23600);
      expect(find.byType(DocEditorPanel), findsNothing);
    });
  }

  testWidgets('an edit the ledger refuses is not saved, and stays open', (
    tester,
  ) async {
    final books = _Books(tester, ledger: _ClosedMonth());
    await books.save(_doc());
    await books.save(_doc(price: 20000), over: books.stored);
    expectMessage(
      tester,
      booksEn.booksCouldNotCreateEntry,
      detail: booksEn.booksMonthIsClosed('Oct 2026'),
      tone: FlipperMessageTone.error,
    );
    expect(find.byType(DocEditorPanel), findsOneWidget);
    expect(books.stored.total, 11800);
  });

  testWidgets('an invoice is paid once recorded, however the panel is left', (
    tester,
  ) async {
    final books = _Books(tester);
    await books.save(_doc());
    await books.pay();
    expect(
      find.text(booksEn.booksInvoicePaidMessage('RWF 11,800', 'Globex')),
      findsOneWidget,
    );
    // Left without "Done".
    tester.widget<PaymentModalPanel>(find.byType(PaymentModalPanel)).onClose();
    await tester.pumpAndSettle();
    expect(books.stored.status, DocStatus.paid);
    expect(books.stored.amountPaid, 11800);

    await books.open(
      BillingUiState(kind: DocKind.invoice, preview: books.stored),
      docs: [books.stored],
    );
    expect(find.text(booksEn.booksRecordPayment), findsNothing);
  });

  testWidgets('a panel still open on a paid invoice records nothing', (
    tester,
  ) async {
    final books = _Books(tester);
    await books.save(_doc());
    final before = books.stored;
    await books.pay();
    expect(books.ledger.entries, hasLength(2));

    await books.open(
      BillingUiState(kind: DocKind.invoice, paying: before),
      docs: [books.stored],
    );
    await tapAndSettle(tester, find.text(booksEn.booksRecordPayment).last);
    expect(books.ledger.entries, hasLength(2));
  });

  testWidgets('a payment half saved keeps its amount, and takes the account it '
      'is tried again with', (tester) async {
    final books = _Books(tester);
    await books.save(_doc());
    books.documents.failures = 1;
    await books.pay(amount: 5000);
    expectMessage(
      tester,
      booksEn.booksPaymentFailed,
      detail: 'store closed',
      tone: FlipperMessageTone.error,
    );
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).enabled,
      isFalse,
    );

    await tapAndSettle(tester, find.byType(ChoiceChip).last);
    final account = books.ledger.entries.last.lines.first.ac;
    await tapAndSettle(tester, find.text(booksEn.booksRecordPayment).last);
    expect(books.ledger.entries, hasLength(2));
    expect(books.ledger.entries.last.lines.first.ac, isNot(account));
    expect(books.stored.amountPaid, 5000);
  });

  testWidgets('the amount cannot change while the payment is saved', (
    tester,
  ) async {
    final ledger = _SlowLedger();
    final books = _Books(tester, ledger: ledger);
    await books.save(_doc());
    final wait = ledger.wait = Completer<void>();
    await books.pay();
    bool? enabled() =>
        tester.widget<TextFormField>(find.byType(TextFormField)).enabled;
    expect(enabled(), isFalse);
    wait.complete();
    await tester.pumpAndSettle();
    expect(books.stored.amountPaid, 11800);
  });

  testWidgets('a document that could not be saved says so, and saving again '
      'keeps one entry', (tester) async {
    final books = _Books(tester);
    books.documents.failures = 1;
    await books.save(_doc());
    expectMessage(
      tester,
      booksEn.booksCouldNotCreateEntry,
      detail: 'store closed',
      tone: FlipperMessageTone.error,
    );
    final editor = tester.widget<DocEditorPanel>(find.byType(DocEditorPanel));
    editor.onSaved(_doc(), 'send');
    await tester.pumpAndSettle();
    expect(find.byType(DocEditorPanel), findsNothing);
    expect(books.ledger.entries, hasLength(1));
    expect(books.stored.total, 11800);
  });

  testWidgets('an edit keeps a payment made after the editor opened', (
    tester,
  ) async {
    final books = _Books(tester);
    await books.save(_doc());
    final before = books.stored;
    await books.pay(amount: 5000);
    await books.open(
      BillingUiState(kind: DocKind.invoice, editing: before),
      docs: [books.stored],
    );
    tester
        .widget<DocEditorPanel>(find.byType(DocEditorPanel))
        .onSaved(_doc(price: 20000).copyWith(uuid: before.uuid), 'send');
    await tester.pumpAndSettle();
    expect(books.stored.total, 23600);
    expect(books.stored.amountPaid, 5000);
  });

  testWidgets('a part payment leaves the rest to pay', (tester) async {
    final books = _Books(tester);
    await books.save(_doc());
    await books.pay(amount: 5000);
    expect(
      find.text(
        booksEn.booksInvoicePartPaidMessage('Globex', 'RWF 5,000', 'RWF 6,800'),
      ),
      findsOneWidget,
    );
    expect(books.stored.status, DocStatus.sent);
    expect(books.stored.amountPaid, 5000);

    await books.pay();
    expect(books.stored.status, DocStatus.paid);
    expect(books.stored.amountPaid, 11800);
    expect(books.ledger.entries.skip(1).map((e) => e.lines.first.dr), [
      5000,
      6800,
    ]);
  });

  testWidgets('a bill paid in two parts', (tester) async {
    final books = _Books(tester, kind: DocKind.bill);
    await books.save(_doc());
    await books.pay(amount: 5000);
    expect(
      find.text(
        booksEn.booksBillPartPaidMessage('RWF 5,000', 'RWF 6,800', 'Globex'),
      ),
      findsOneWidget,
    );
    await books.pay();
    expect(
      find.text(booksEn.booksBillSettledMessage('RWF 6,800', 'Globex')),
      findsOneWidget,
    );
    expect(books.ledger.entries, hasLength(3));
    expect(books.stored.status, DocStatus.paid);
  });

  testWidgets('a paid invoice raised to more owes only the difference', (
    tester,
  ) async {
    final books = _Books(tester);
    await books.save(_doc());
    await books.pay();
    await books.save(_doc(price: 20000), over: books.stored);
    expect(books.stored.status, DocStatus.sent);
    expect(books.stored.amountPaid, 11800);

    await books.pay();
    expect(books.ledger.entries.last.lines.first.dr, 11800);
    expect(books.stored.amountPaid, 23600);
  });

  testWidgets('a draft cannot be paid', (tester) async {
    final draft = _doc(status: DocStatus.draft);
    await _Books(tester).open(
      BillingUiState(kind: DocKind.invoice, preview: draft),
      docs: [draft],
    );
    expect(find.byType(DocPreviewPanel), findsOneWidget);
    expect(find.text(booksEn.booksRecordPayment), findsNothing);
  });

  testWidgets('the preview opens the invoice as it is now', (tester) async {
    final books = _Books(tester);
    await books.save(_doc());
    final before = books.stored;
    await books.pay(amount: 5000);

    Future<DocPreviewPanel> preview() async {
      await books.open(
        BillingUiState(kind: DocKind.invoice, preview: before),
        docs: [books.stored],
      );
      return tester.widget<DocPreviewPanel>(find.byType(DocPreviewPanel));
    }

    (await preview()).onPay();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PaymentModalPanel>(find.byType(PaymentModalPanel))
          .doc
          .amountPaid,
      5000,
    );
    (await preview()).onEdit();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DocEditorPanel>(find.byType(DocEditorPanel))
          .doc!
          .amountPaid,
      5000,
    );
  });
}
