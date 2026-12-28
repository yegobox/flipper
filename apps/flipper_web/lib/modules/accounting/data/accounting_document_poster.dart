import 'package:flipper_accounting/journal_entry_id.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/chart_account_resolver.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_ledger_repository.dart';
import 'package:intl/intl.dart';

/// A document was not deleted because payments are recorded on it.
class DocumentHasPaymentsException implements Exception {
  const DocumentHasPaymentsException();
}

/// Auto-posts balanced journal entries for invoices, bills, and payments.
///
/// A document has one entry, found by its number. Posting an edited document
/// again changes that entry; it keeps the day it was first posted.
class DocumentJournalPoster {
  const DocumentJournalPoster(this._ledger, this._accounts);

  final AccountingLedgerRepository _ledger;
  final List<Account> _accounts;

  ChartAccountResolver get _roles => ChartAccountResolver(_accounts);

  Future<void> postInvoiceSent({
    required String businessId,
    required AccountingDocument doc,
  }) async {
    final totals = docTotals(doc.lines);
    final ar = _roles.receivable;
    final revenue = _roles.salesRevenue;
    final vat = _roles.vatPayable;
    if (ar == null || revenue == null || vat == null) return;

    await _post(
      businessId: businessId,
      entry: _entry(
        doc: doc,
        memo: 'Invoice ${doc.id} — ${doc.who}',
        src: 'Invoice',
        lines: [
          JournalLine(ac: ar, dr: totals.total),
          JournalLine(ac: revenue, cr: totals.subtotal),
          JournalLine(ac: vat, cr: totals.vat),
        ],
      ),
      journalCode: 'sales',
      transactionId: doc.id,
    );
  }

  /// [capitalizeVat]: the business is not registered for VAT, so it cannot
  /// reclaim the bill's VAT. The whole total is then stock (or expense) and
  /// nothing goes to 2100 VAT Payable.
  Future<void> postBillRecorded({
    required String businessId,
    required AccountingDocument doc,
    bool capitalizeVat = false,
  }) async {
    final totals = docTotals(doc.lines);
    final inventory = _roles.inventory ?? _roles.operatingExpense;
    final vat = _roles.vatPayable;
    final ap = _roles.payable;
    final vatDebit = capitalizeVat ? 0 : totals.vat;
    if (inventory == null || (vat == null && vatDebit > 0) || ap == null) {
      return;
    }

    await _post(
      businessId: businessId,
      entry: _entry(
        doc: doc,
        memo: 'Bill ${doc.id} — ${doc.who}',
        src: 'Bill',
        lines: [
          JournalLine(ac: inventory, dr: totals.total - vatDebit),
          if (vatDebit > 0) JournalLine(ac: vat!, dr: vatDebit),
          JournalLine(ac: ap, cr: totals.total),
        ],
      ),
      journalCode: 'misc',
      transactionId: doc.id,
    );
  }

  Future<void> postInvoicePayment({
    required String businessId,
    required AccountingDocument doc,
    required String paymentAccount,
    required int amount,
  }) async {
    final ar = _roles.receivable;
    if (ar == null) return;

    await _post(
      businessId: businessId,
      entry: _entry(
        doc: doc,
        memo: 'Payment received — ${doc.who}',
        src: 'Invoice',
        ref: 'RCT-${doc.id}',
        lines: [
          JournalLine(ac: paymentAccount, dr: amount),
          JournalLine(ac: ar, cr: amount),
        ],
      ),
      journalCode: 'sales',
      transactionId: _paymentKey(doc, amount),
      entryId: _paymentEntryId(businessId, doc, amount),
    );
  }

  Future<void> postBillPayment({
    required String businessId,
    required AccountingDocument doc,
    required String paymentAccount,
    required int amount,
  }) async {
    final ap = _roles.payable;
    if (ap == null) return;

    await _post(
      businessId: businessId,
      entry: _entry(
        doc: doc,
        memo: 'Bill payment — ${doc.who}',
        src: 'Bill',
        ref: 'PAY-${doc.id}',
        lines: [
          JournalLine(ac: ap, dr: amount),
          JournalLine(ac: paymentAccount, cr: amount),
        ],
      ),
      journalCode: 'misc',
      transactionId: _paymentKey(doc, amount),
      entryId: _paymentEntryId(businessId, doc, amount),
    );
  }

  /// Takes the entry of [doc] out of the books before it is deleted.
  ///
  /// Throws a [DocumentHasPaymentsException] when money was recorded on it,
  /// which includes payments the document itself does not know of: until
  /// 28 Dec 2026 a part payment was only written to the ledger.
  Future<void> cancelDocument({
    required String businessId,
    required DocKind kind,
    required AccountingDocument doc,
  }) async {
    final isInvoice = kind == DocKind.invoice;
    final onLedger = await _ledger.transactionIdsByReference(
      businessId: businessId,
      reference: '${isInvoice ? 'RCT' : 'PAY'}-${doc.id}',
    );
    if (docHasPayments(doc) ||
        onLedger.any(
          (id) =>
              id.startsWith('${doc.id}-pay-') ||
              id.startsWith('${doc.uuid}-pay-'),
        )) {
      throw const DocumentHasPaymentsException();
    }
    await _ledger.cancelJournalEntries(
      businessId: businessId,
      transactionId: doc.id,
      source: isInvoice ? 'Invoice' : 'Bill',
      // A draft has no entry.
      mustExist: doc.status != DocStatus.draft,
    );
  }

  /// Names a payment by what was already paid before it: recording the same
  /// one again finds it, and the next instalment gets its own.
  static String _paymentKey(AccountingDocument doc, int amount) =>
      '${doc.id}-pay-${doc.amountPaid}-$amount';

  static String _paymentEntryId(
    String businessId,
    AccountingDocument doc,
    int amount,
  ) =>
      'je_${businessId}_${slugifyJournalIdPart(doc.id)}'
      '_pay_${doc.amountPaid}_$amount';

  JournalEntry _entry({
    required AccountingDocument doc,
    required String memo,
    required String src,
    required List<JournalLine> lines,
    String? ref,
  }) {
    final n = DateTime.now().microsecondsSinceEpoch % 10000;
    return JournalEntry(
      id: 'JE-${1040 + n}',
      date: DateFormat('d MMM y').format(DateTime.now()),
      memo: memo,
      ref: ref ?? doc.id,
      status: JournalStatus.posted,
      src: src,
      lines: lines,
    );
  }

  Future<void> _post({
    required String businessId,
    required JournalEntry entry,
    required String journalCode,
    required String transactionId,
    String? entryId,
  }) async {
    await _ledger.ensureSeeded(businessId: businessId);

    final existing = await _ledger.findEntryIdByTransactionId(
      businessId: businessId,
      transactionId: transactionId,
    );
    if (existing != null) {
      await _ledger.reviseJournalEntry(
        businessId: businessId,
        entryId: existing,
        memo: entry.memo,
        lines: entry.lines,
        // A payment has its own id; one tried again may use another account.
        totalOnly: entryId == null,
      );
      if (entryId != null) {
        // A first try may have stopped before it was posted.
        await _ledger.postJournalEntry(
          businessId: businessId,
          entryId: existing,
        );
      }
      return;
    }

    await _ledger.batchWrites(
      businessId: businessId,
      perfLabel: 'books.save_doc',
      writes: () async {
        final id = await _ledger.createJournalEntry(
          businessId: businessId,
          entry: entry,
          transactionId: transactionId,
          journalCode: journalCode,
          entryId: entryId,
        );
        await _ledger.postJournalEntry(businessId: businessId, entryId: id);
      },
    );
  }
}
