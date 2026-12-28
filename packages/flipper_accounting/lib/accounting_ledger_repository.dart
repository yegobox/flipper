import 'package:flipper_accounting/accounting_models.dart';

/// Backend-agnostic contract for GL data (chart of accounts, journals, bank lines).
abstract class AccountingLedgerRepository {
  /// Ensures default COA, journals, and settings exist for [businessId].
  Future<void> ensureSeeded({required String businessId});

  Stream<List<Account>> watchChartOfAccounts({required String businessId});

  /// Adds a new chart-of-accounts row. Throws if [account.code] already exists.
  Future<void> createChartOfAccount({
    required String businessId,
    required Account account,
  });

  Stream<List<JournalEntry>> watchJournalEntries({
    required String businessId,
    DateTime? startDate,
    DateTime? endDate,
  });

  /// Returns existing entry id when [transactionId] was already posted.
  Future<String?> findEntryIdByTransactionId({
    required String businessId,
    required String transactionId,
  });

  /// True when an entry with backend id [entryId] already exists (used with
  /// deterministic ids for cheap idempotency checks).
  Future<bool> entryExists({
    required String businessId,
    required String entryId,
  });

  /// [entryId] pins the backend document id. Deterministic ids (e.g.
  /// `je_<businessId>_<transactionId>_sale`) let concurrent posters on
  /// different peers converge on the same document instead of duplicating.
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  });

  Future<void> updateJournalEntry({
    required String businessId,
    required String entryId,
    required JournalEntry entry,
  });

  /// Makes the stored entry [entryId] say [memo] and [lines], and keeps its
  /// date, number and status. Used when the document behind it was edited.
  ///
  /// An entry that already says this is left alone. With [totalOnly] the same
  /// memo and total are enough: changing only a document's due date then never
  /// touches the ledger or a closed month, nor splits the VAT by today's rule.
  Future<void> reviseJournalEntry({
    required String businessId,
    required String entryId,
    required String memo,
    required List<JournalLine> lines,
    bool totalOnly = false,
  });

  /// Takes the entries [source] posted under [transactionId] out of the books,
  /// because the document behind them is being deleted. They stay in the
  /// journal without amounts and give up their key, so a new document with the
  /// same number gets an entry of its own.
  ///
  /// With [mustExist] an entry that is not here, or not all of it, is an
  /// [EntryNotSyncedException]: it would come in later with its amounts. One
  /// already taken out is fine.
  Future<void> cancelJournalEntries({
    required String businessId,
    required String transactionId,
    required String source,
    bool mustExist = false,
  });

  /// Transaction ids of the entries that carry [reference].
  Future<List<String>> transactionIdsByReference({
    required String businessId,
    required String reference,
  });

  /// Runs a save's [writes] (create, post, audit…) as one unit for anything
  /// watching the ledger: on Ditto the journal is read again once, after the
  /// last write, instead of after each one. [perfLabel] names the save in the
  /// UI-stall trail.
  Future<T> batchWrites<T>({
    required String businessId,
    required Future<T> Function() writes,
    String perfLabel = 'books.save',
  });

  /// Transitions a journal entry to `posted`.
  ///
  /// When [onlyIfPending] is true, only updates rows still in `pending` status
  /// (first-write-wins for concurrent approval). Returns whether this call
  /// applied the transition.
  Future<bool> postJournalEntry({
    required String businessId,
    required String entryId,
    bool onlyIfPending = false,
  });

  Stream<List<BankLine>> watchBankLines({
    required String businessId,
    String bankAccountCode = '1020',
  });

  Future<void> upsertBankLine({
    required String businessId,
    required BankLine line,
    String bankAccountCode = '1020',
    String? id,
    String? matchedJournalEntryId,
    String? matchedEntryNumber,
  });

  /// Removes all imported bank statement lines for [businessId] (debug / re-import).
  Future<void> clearBankStatementLines({
    required String businessId,
    String bankAccountCode = '1020',
  });

  Future<Map<String, dynamic>?> fetchSettings({required String businessId});

  /// Sum of inventory value (supply_price × current_stock) for a branch.
  Future<int> fetchInventoryValue({required String branchId});
}

/// The entry of a document has not reached this device yet.
class EntryNotSyncedException implements Exception {
  const EntryNotSyncedException();
}

/// Starts the memo of an entry that was taken out of the books.
const cancelledMemoMark = 'Deleted · ';

/// Memo and key of an entry taken out by
/// [AccountingLedgerRepository.cancelJournalEntries].
({String memo, String transactionId}) cancelledEntry({
  required String entryId,
  required String memo,
  required String transactionId,
}) => (
  memo: '$cancelledMemoMark$memo',
  transactionId: '$transactionId-deleted-$entryId',
);

/// Whether [key] is what [cancelledEntry] made of [transactionId].
bool isCancelledKey(String key, {required String transactionId}) =>
    key.startsWith('$transactionId-deleted-');
