import 'dart:async';

import 'package:ditto_live/ditto_live.dart' show Ditto;
import 'package:flipper_accounting/accounting_ditto_store.dart' show DittoWrite;
import 'package:flipper_web/core/ditto/ditto_cloud_write.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/mapper/ledger_row_mapper.dart';
import 'package:flipper_web/modules/accounting/data/repository/coalesced_rows.dart';
import 'package:flutter/foundation.dart' hide Category;

import 'ditto_core_mixin.dart';
import 'ditto_rows_off_ui.dart';
import 'shared_change_feeds.dart';

mixin AccountingMixin on DittoCore {
  Future<void> upsertChartOfAccount(
    String businessId,
    Account account, {
    String? id,
    int openingBalance = 0,
  }) async {
    if (!isReady()) return handleNotInitialized('upsertChartOfAccount');
    // Same id the data-connector seeds (`coa_{business_id}_{code}`), so a
    // client seed and a server seed write one document, not two.
    final docId = id ?? 'coa_${businessId}_${account.code}';
    final data = LedgerRowMapper.accountToRow(
      account,
      businessId: businessId,
      id: docId,
      openingBalance: openingBalance,
    );
    await executeUpsert('chart_of_accounts', docId, data);
  }

  Future<void> upsertJournalEntryHeader(
    String businessId,
    Map<String, dynamic> header,
    String docId,
  ) async {
    if (dittoInstance == null)
      return handleNotInitialized('upsertJournalEntryHeader');
    await executeUpsert('journal_entries', docId, {
      ...header,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> upsertJournalLine(
    String businessId,
    String journalEntryId,
    JournalLine line, {
    String? id,
  }) async {
    if (dittoInstance == null) return handleNotInitialized('upsertJournalLine');
    final docId = id ?? '${journalEntryId}_${line.ac}';
    final data = LedgerRowMapper.lineToRow(
      journalEntryId: journalEntryId,
      line: line,
      id: docId,
    );
    await executeUpsert('journal_lines', docId, {
      ...data,
      'businessId': businessId,
      'business_id': businessId,
    });
  }

  Future<void> upsertAccountingDocument(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async {
    if (dittoInstance == null)
      return handleNotInitialized('upsertAccountingDocument');
    await executeUpsert('accounting_documents', docId, {
      ...data,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  /// What [executeTogether] writes to; a test puts a fake here, because
  /// [Ditto] is final.
  @visibleForTesting
  dynamic get transactionTarget => dittoInstance;

  /// The web store is in memory: what it could not send is gone on reload.
  @visibleForTesting
  bool get inMemory => kIsWeb;

  /// Runs [writes] as one transaction. A `DELETE` here is for every device;
  /// [executeRemove] only evicts from this one, and sync brings it back.
  Future<void> executeTogether(List<DittoWrite> writes) async {
    final target = transactionTarget;
    if (target == null) throw StateError('Ditto not initialized');
    if (inMemory && target is Ditto) await ensureDittoCloudWriteReady(target);
    await target.store.transaction((dynamic txn) async {
      for (final write in writes) {
        await txn.execute(write.dql, arguments: write.args);
      }
    });
  }

  Future<void> upsertRecurringSchedule(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async {
    if (dittoInstance == null) {
      return handleNotInitialized('upsertRecurringSchedule');
    }
    await executeUpsert('accounting_recurring_schedules', docId, {
      ...data,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> upsertFiscalPeriod(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async {
    if (dittoInstance == null) {
      return handleNotInitialized('upsertFiscalPeriod');
    }
    await executeUpsert('fiscal_periods', docId, {
      ...data,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> deleteRecurringSchedule(String docId) async {
    if (dittoInstance == null) {
      return handleNotInitialized('deleteRecurringSchedule');
    }
    await executeRemove('accounting_recurring_schedules', docId);
  }

  Future<void> upsertAccountingContact(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async {
    if (dittoInstance == null)
      return handleNotInitialized('upsertAccountingContact');
    await executeUpsert('accounting_contacts', docId, {
      ...data,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> deleteAccountingContact(String docId) async {
    if (dittoInstance == null)
      return handleNotInitialized('deleteAccountingContact');
    await executeRemove('accounting_contacts', docId);
  }

  /// Upsert into a canonical party collection (`customers` / `suppliers`).
  /// Row must already carry the full Ditto document shape (see
  /// PartyRowMapper.toDittoRow); only `_id`/`id` are enforced here.
  Future<void> upsertPartyDoc(
    String collection,
    String docId,
    Map<String, dynamic> data,
  ) async {
    if (dittoInstance == null) return handleNotInitialized('upsertPartyDoc');
    await executeUpsert(collection, docId, {
      ...data,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> deletePartyDoc(String collection, String docId) async {
    if (dittoInstance == null) return handleNotInitialized('deletePartyDoc');
    await executeRemove(collection, docId);
  }

  Future<void> upsertAccountingAuditLog(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async {
    if (dittoInstance == null) {
      return handleNotInitialized('upsertAccountingAuditLog');
    }
    await executeUpsert('accounting_audit_logs', docId, {
      ...data,
      'businessId': businessId,
      '_id': docId,
      'id': docId,
    });
  }

  Future<void> upsertBankStatementLine(
    String businessId,
    BankLine line, {
    String? id,
    String bankAccountCode = '1020',
    String? matchedJournalEntryId,
    String? matchedEntryNumber,
  }) async {
    if (dittoInstance == null)
      return handleNotInitialized('upsertBankStatementLine');
    final docId =
        id ?? '${businessId}_${line.date}_${line.amt}_${line.desc.hashCode}';
    final data = LedgerRowMapper.bankLineToRow(
      businessId: businessId,
      line: line,
      bankAccountCode: bankAccountCode,
      id: docId,
      matchedJournalEntryId: matchedJournalEntryId,
      matchedEntryNumber: matchedEntryNumber,
    );
    await executeUpsert('bank_statement_lines', docId, data);
  }

  Future<List<Map<String, dynamic>>> queryCollection(
    String collection,
    String query,
    Map<String, dynamic> args,
  ) async {
    final store = changeFeedStore;
    if (store == null) {
      return handleNotInitializedAndReturn('queryCollection', []);
    }
    final result = await store.execute(query, arguments: args);
    // The ledger reads the business's whole journal through here: fetched in
    // slices that let the UI isolate run, and parsed on another isolate.
    return dittoRowsOffUi(result);
  }

  /// The rows of [query], re-read after changes.
  ///
  /// A change only wakes a coalesced read (see [coalescedRows]); this never
  /// decodes rows inside an observer callback. Registering an observer, and
  /// decoding in its callback, are UI-thread work that froze Windows on a
  /// first Books visit. Every stream over the same query shares one observer
  /// ([changeFeeds]), and the rows of a big result are parsed on another
  /// isolate ([dittoRowsOffUi]).
  ///
  /// The stream is single-subscription and pausable: a paused listener
  /// (Books left for the POS) stops the reads and resumes with one if
  /// anything changed.
  Stream<List<Map<String, dynamic>>> watchCollection(
    String collection,
    String query,
    Map<String, dynamic> args,
  ) {
    final store = changeFeedStore;
    if (store == null) return Stream.value(const <Map<String, dynamic>>[]);
    return coalescedRows(
      perfLabel: 'books.watch_$collection',
      read: () async =>
          dittoRowsOffUi(await store.execute(query, arguments: args)),
      changes: () => watchChanges(collection, query, args),
    );
  }

  /// The store [queryCollection], [watchCollection] and [watchChanges] read.
  /// `dynamic` so tests can swap in a fake, as Ditto's `Store` is a final
  /// class.
  @visibleForTesting
  dynamic get changeFeedStore => dittoInstance?.store;

  /// The change feeds [watchChanges] hands out, one observer per query.
  @visibleForTesting
  final SharedChangeFeeds changeFeeds = SharedChangeFeeds();

  /// Like [watchCollection] but carries no rows: the observer's items are
  /// never read, so Ditto never decodes them on this isolate.
  ///
  /// Every stream over the same query shares one observer, which outlives
  /// its last listener briefly (see [SharedChangeFeeds]), so Books coming
  /// back to a query does not register it again on the UI thread.
  Stream<void> watchChanges(
    String collection,
    String query,
    Map<String, dynamic> args,
  ) {
    final store = changeFeedStore;
    if (store == null) return const Stream<void>.empty();
    return changeFeeds.watch(
      store: store,
      collection: collection,
      query: query,
      arguments: args,
    );
  }
}
