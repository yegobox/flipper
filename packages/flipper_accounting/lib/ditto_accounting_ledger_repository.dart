import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/default_chart_of_accounts_seed.dart';
import 'package:flipper_accounting/ledger_row_mapper.dart';
import 'package:flipper_accounting/accounting_ledger_repository.dart';
import 'package:flipper_accounting/accounting_ditto_store.dart';
import 'package:flipper_accounting/journal_entry_id.dart';
import 'package:flipper_accounting/liquid_accounts.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:intl/intl.dart';

class DittoAccountingLedgerRepository implements AccountingLedgerRepository {
  DittoAccountingLedgerRepository(
    this._ditto, {
    this.closedPeriodRule = ClosedPeriodRule.postLater,
  });

  final AccountingDittoStore _ditto;

  /// What [createJournalEntry] and [updateJournalEntry] do with an entry dated
  /// in a closed month. Changing or approving one that is stored there is
  /// always refused.
  final ClosedPeriodRule closedPeriodRule;

  Future<ClosedPeriods> _closedPeriods(String businessId) =>
      ClosedPeriods.read(_ditto, businessId);

  /// What [_closedPeriodsForPosting] read last, and when.
  final Map<String, (ClosedPeriods, DateTime)> _recentPeriods = {};

  /// The closed months for a posting that must go on
  /// ([ClosedPeriodRule.postLater]): read once per batch, and none when they
  /// cannot be read.
  Future<ClosedPeriods> _closedPeriodsForPosting(String businessId) async {
    final recent = _recentPeriods[businessId];
    if (recent != null &&
        DateTime.now().difference(recent.$2) < const Duration(seconds: 30)) {
      return recent.$1;
    }
    try {
      final periods = await _closedPeriods(businessId);
      _recentPeriods[businessId] = (periods, DateTime.now());
      return periods;
    } catch (e) {
      debugPrint('[Accounting] closed months not read, posting as dated: $e');
      return const ClosedPeriods([]);
    }
  }

  /// [entry], or a copy on the first open day when its month is closed.
  Future<JournalEntry> _inOpenPeriod(
    String businessId,
    JournalEntry entry, [
    DateTime? recordedAt,
  ]) async {
    final day = LedgerRowMapper.entryDay(entry);
    final refuse = closedPeriodRule == ClosedPeriodRule.refuse;
    final periods = refuse
        ? await _closedPeriods(businessId)
        : await _closedPeriodsForPosting(businessId);
    if (refuse) periods.check(day);
    final open = periods.firstOpenAfter(day, recordedAt: recordedAt);
    if (open == null) return entry;
    final format = DateFormat('d MMM y');
    return JournalEntry(
      id: entry.id,
      uuid: entry.uuid,
      date: format.format(open),
      memo: '${entry.memo} · dated ${format.format(day)}',
      ref: entry.ref,
      status: entry.status,
      src: entry.src,
      lines: entry.lines,
    );
  }

  /// Throws when the stored entry [entryId] is in a closed month.
  Future<void> _checkStoredEntryIsOpen(
    String businessId,
    String entryId,
  ) async {
    final rows = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE _id = :entryId',
      {'entryId': entryId},
    );
    if (rows.isEmpty) return;
    final row = rows.first;
    (await _closedPeriods(
      businessId,
    )).check(_parseEntryRowDate(row['entry_date'] ?? row['entryDate']));
  }

  @override
  Future<void> ensureSeeded({required String businessId}) async {
    if (!_ditto.isReady()) {
      debugPrint('[Accounting] Ditto COA seed skipped — not ready');
      return;
    }
    if (!_ditto.isCloudReady()) {
      debugPrint(
        '[Accounting] Ditto COA seed proceeding locally — cloud sync not ready',
      );
    }
    // A provider account (the connector adds one when that bank's first SMS
    // lands) does not count: a chart holding only "Bank · BK" still needs
    // the seed.
    final existing = await _ditto.queryCollection(
      'chart_of_accounts',
      'SELECT _id FROM chart_of_accounts WHERE businessId = :businessId '
          'AND NOT (code IN :providerCodes) LIMIT 1',
      {
        'businessId': businessId,
        'providerCodes': [for (final a in providerAccounts) a.code],
      },
    );
    if (existing.isNotEmpty) {
      debugPrint(
        '[Accounting] Ditto COA seed skipped — chart already present '
        'businessId=$businessId',
      );
      return;
    }
    debugPrint(
      '[Accounting] Ditto COA seed upserting ${defaultChartOfAccountsSeed.length} '
      'accounts businessId=$businessId',
    );
    for (final account in defaultChartOfAccountsSeed) {
      await _ditto.upsertChartOfAccount(businessId, account);
    }
    final visible = await _pollChartOfAccounts(businessId);
    debugPrint(
      '[Accounting] Ditto COA seed completed '
      '(${visible.length} rows visible via DQL)',
    );
    if (visible.isEmpty) {
      debugPrint(
        '[Accounting] WARNING: COA seed DQL still empty after upserts — '
        'data may appear after replication (common on dart2wasm)',
      );
    }
  }

  Future<List<Map<String, dynamic>>> _pollChartOfAccounts(
    String businessId, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final rows = await _ditto.queryCollection(
        'chart_of_accounts',
        'SELECT _id FROM chart_of_accounts WHERE businessId = :businessId',
        {'businessId': businessId},
      );
      if (rows.isNotEmpty) return rows;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return _ditto.queryCollection(
      'chart_of_accounts',
      'SELECT _id FROM chart_of_accounts WHERE businessId = :businessId',
      {'businessId': businessId},
    );
  }

  @override
  Future<void> createChartOfAccount({
    required String businessId,
    required Account account,
  }) async {
    final existing = await _ditto.queryCollection(
      'chart_of_accounts',
      'SELECT _id FROM chart_of_accounts WHERE businessId = :businessId AND code = :code',
      {'businessId': businessId, 'code': account.code},
    );
    if (existing.isNotEmpty) {
      throw StateError('Account code ${account.code} already exists');
    }
    await _ditto.upsertChartOfAccount(businessId, account);
  }

  @override
  Stream<List<Account>> watchChartOfAccounts({required String businessId}) {
    return _ditto
        .watchCollection(
          'chart_of_accounts',
          'SELECT * FROM chart_of_accounts '
              'WHERE businessId = :businessId OR business_id = :businessId',
          {'businessId': businessId},
        )
        .map(
          (rows) =>
              dedupeChartOfAccountRows(
                    rows.where(
                      (r) => r['isActive'] != false && r['is_active'] != false,
                    ),
                  )
                  .map(
                    (r) => LedgerRowMapper.accountFromRow(
                      r,
                      balance: _int(
                        r['openingBalance'] ?? r['opening_balance'],
                      ),
                    ),
                  )
                  .toList()
                ..sort((a, b) => a.code.compareTo(b.code)),
        );
  }

  /// One row per account code.
  ///
  /// The client used to seed `<biz>_<code>` while the data-connector seeds
  /// `coa_<biz>_<code>`, so many businesses hold two documents per account.
  /// Balances are keyed by code, so every copy showed the full balance and
  /// every report that sums the chart counted it twice. Keeps the `coa_`
  /// document and carries over an opening balance only the other copy has.
  @visibleForTesting
  static List<Map<String, dynamic>> dedupeChartOfAccountRows(
    Iterable<Map<String, dynamic>> rows,
  ) {
    final byCode = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final code = (row['code'] ?? '').toString();
      final kept = byCode[code];
      if (kept == null) {
        byCode[code] = row;
        continue;
      }
      final rowWins = _isCanonicalCoaRow(row) && !_isCanonicalCoaRow(kept);
      final winner = rowWins ? row : kept;
      final loser = rowWins ? kept : row;
      final winnerOpening = _int(
        winner['openingBalance'] ?? winner['opening_balance'],
      );
      final loserOpening = _int(
        loser['openingBalance'] ?? loser['opening_balance'],
      );
      byCode[code] = winnerOpening == 0 && loserOpening != 0
          ? {...winner, 'openingBalance': loserOpening}
          : winner;
    }
    return byCode.values.toList();
  }

  static bool _isCanonicalCoaRow(Map<String, dynamic> row) =>
      (row['_id'] ?? row['id'] ?? '').toString().startsWith('coa_');

  /// One ledger source per business, shared by every [watchJournalEntries]
  /// caller: the period and the through-period-end streams read the same
  /// rows once and differ only in the date filter applied to them.
  final Map<String, _JournalLedgerSource> _ledgerSources = {};

  /// Live ledger sources, one per watched business.
  @visibleForTesting
  int get ledgerSourceCount => _ledgerSources.length;

  /// How long a failed ledger change feed waits before it is registered
  /// again.
  @visibleForTesting
  static Duration changeFeedRetry = const Duration(seconds: 5);

  /// How long a failed ledger read waits before it is tried again.
  @visibleForTesting
  static Duration readRetry = const Duration(seconds: 5);

  /// The longest a write may hold the ledger's refresh back; after this the
  /// ledger reads again even if the write never finishes.
  @visibleForTesting
  static Duration writeHoldLimit = const Duration(seconds: 10);

  /// Runs [writes] with this business's ledger refresh held back, then reads
  /// the ledger once.
  ///
  /// A save writes a header, each line and then the post, one await at a
  /// time. Without the hold, every pause longer than the coalesce window
  /// reloaded and decoded the business's whole journal on the UI thread
  /// mid-save, which froze Books while recording on a busy till.
  @override
  Future<T> batchWrites<T>({
    required String businessId,
    required Future<T> Function() writes,
    String perfLabel = 'books.save',
  }) {
    final holds = _LedgerWriteHolds.of(_ditto);
    final token = holds.hold(businessId);
    return PerfTrack.track(perfLabel, () async {
      try {
        return await writes();
      } finally {
        holds.release(businessId, token);
      }
    });
  }

  @override
  Stream<List<JournalEntry>> watchJournalEntries({
    required String businessId,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    _JournalLedgerSource? source;
    StreamSubscription<_JournalLedgerSnapshot>? sub;
    late final StreamController<List<JournalEntry>> out;

    List<JournalEntry> pick(_JournalLedgerSnapshot snap) =>
        snap.entriesIn(startDate: startDate, endDate: endDate);

    void follow(_JournalLedgerSource s) {
      sub = s.snapshots.listen(
        (snap) => out.add(pick(snap)),
        onError: out.addError,
      );
    }

    void attach() {
      final s = source = _ledgerSources.putIfAbsent(
        businessId,
        () => _JournalLedgerSource(
          _ditto,
          businessId,
          _LedgerWriteHolds.of(_ditto),
        ),
      );
      s.listeners++;
      s.active++;
      follow(s);
      // A shared source may have gone stale while every caller was paused:
      // the catch-up read sends that one.
      final latest = s.latest;
      if (latest != null && !s.stale) out.add(pick(latest));
      s.start();
      // Like a resume: catch up on a stale journal, and retry a failed read
      // (a listener would otherwise wait for the next change with neither
      // data nor an error).
      s.resumed();
    }

    // The bookkeeping is synchronous, so a listen right after a cancel
    // attaches to a fresh source rather than to one that is being disposed.
    Future<void> detach() async {
      final current = sub;
      sub = null;
      final s = source;
      source = null;
      if (s != null && current != null) s.active--;
      final last = s != null && --s.listeners == 0;
      if (last && identical(_ledgerSources[businessId], s)) {
        _ledgerSources.remove(businessId);
      }
      await current?.cancel();
      if (s != null && last) await s.dispose();
    }

    out = StreamController<List<JournalEntry>>(
      onListen: attach,
      // Books' providers are not auto-dispose: leaving Books only pauses
      // them. A paused caller stops following the journal, so once every
      // caller is paused the source stops reading (every sale re-read the
      // business's whole journal off-screen, and the paused stream buffered
      // each copy). It stays attached, though: the source keeps its change
      // feeds, because registering them again is a synchronous Ditto call on
      // the UI thread that blocked for a minute or more on a busy till.
      onPause: () {
        final s = source;
        final current = sub;
        if (s == null || current == null) return;
        sub = null;
        s.active--;
        unawaited(current.cancel());
      },
      onResume: () {
        final s = source;
        if (s == null || sub != null) return;
        s.active++;
        follow(s);
        // Current: hand it over now. Stale: the catch-up read sends it.
        final latest = s.latest;
        if (latest != null && !s.stale) out.add(pick(latest));
        s.resumed();
      },
      onCancel: detach,
    );
    return out.stream;
  }

  /// Minimal header when lines replicated but `journal_entries` header is absent
  /// (common when the connector posted lines before GL sync subscriptions existed).
  static Map<String, dynamic> _syntheticHeaderFromEntryId(
    String entryId,
    String businessId,
  ) {
    final parsed = _parseDeterministicEntryId(entryId);
    final txnId = parsed?.$2 ?? '';
    final ref8 = txnId.length >= 8
        ? txnId.substring(0, 8).toUpperCase()
        : txnId;
    final suffix = parsed?.$3 ?? 'sale';
    final humanId = suffix == 'sale' ? 'JE-$ref8' : 'JE-$ref8-P';
    final memo = suffix == 'sale'
        ? 'Sale · $ref8'
        : suffix.startsWith('pay')
        ? 'Loan payment · $ref8'
        : 'Journal · $ref8';
    return {
      'id': entryId,
      '_id': entryId,
      'businessId': businessId,
      'business_id': businessId,
      'entryNumber': humanId,
      'entry_number': humanId,
      'reference': ref8,
      'memo': memo,
      'status': 'posted',
      'source': 'POS',
      if (txnId.isNotEmpty) 'transactionId': txnId,
      if (txnId.isNotEmpty) 'transaction_id': txnId,
    };
  }

  /// `je_<businessUuid>_<txnUuid>_sale` or `je_<biz>_<txn>_pay_<key>`.
  static (String, String, String)? _parseDeterministicEntryId(String entryId) {
    if (!entryId.startsWith('je_')) return null;
    final rest = entryId.substring(3);
    final payIdx = rest.indexOf('_pay_');
    if (payIdx != -1) {
      final before = rest.substring(0, payIdx);
      final key = rest.substring(payIdx + 5);
      final bizTxn = before.split('_');
      if (bizTxn.length < 2) return null;
      final txnId = bizTxn.last;
      final bizId = bizTxn.sublist(0, bizTxn.length - 1).join('_');
      return (bizId, txnId, 'pay_$key');
    }
    if (rest.endsWith('_sale')) {
      final base = rest.substring(0, rest.length - 5);
      final bizTxn = base.split('_');
      if (bizTxn.length < 2) return null;
      final txnId = bizTxn.last;
      final bizId = bizTxn.sublist(0, bizTxn.length - 1).join('_');
      return (bizId, txnId, 'sale');
    }
    return null;
  }

  static DateTime? _parseEntryRowDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final iso = DateTime.tryParse(text);
    if (iso != null) return iso;
    for (final pattern in ['d MMM y', 'MMM d y', 'MMM d', 'd MMM']) {
      try {
        return DateFormat(pattern).parse(text);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  @override
  Future<String?> findEntryIdByTransactionId({
    required String businessId,
    required String transactionId,
  }) async {
    final rows = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE businessId = :businessId AND transactionId = :txnId',
      {'businessId': businessId, 'txnId': transactionId},
    );
    if (rows.isEmpty) return null;
    return (rows.first['id'] ?? rows.first['_id']).toString();
  }

  @override
  Future<bool> entryExists({
    required String businessId,
    required String entryId,
  }) async {
    final rows = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE _id = :entryId',
      {'entryId': entryId},
    );
    return rows.isNotEmpty;
  }

  /// [recordedAt] is when the record behind [entry] was made, for a caller
  /// that can post one record again from another device
  /// (see [ClosedPeriods.firstOpenAfter]).
  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
    DateTime? recordedAt,
  }) async {
    // Line doc ids are `<entryId>_<accountCode>` (accounting_mixin), so an
    // entry cannot carry two lines on the same account code. entry.id is the
    // human reference ('Auto · JE-9536'), so it is slugified first: ids outside
    // [A-Za-z0-9_-] are rejected by data-connector when approving the entry.
    entryId ??= generateJournalEntryId(
      businessId: businessId,
      entryRef: entry.id,
      microsecondsSinceEpoch: DateTime.now().microsecondsSinceEpoch,
    );
    final header = LedgerRowMapper.entryToRow(
      businessId: businessId,
      entry: await _inOpenPeriod(businessId, entry, recordedAt),
      id: entryId,
      transactionId: transactionId,
    );
    final id = entryId;
    return batchWrites(
      businessId: businessId,
      perfLabel: 'books.write_entry',
      writes: () async {
        await _ditto.upsertJournalEntryHeader(businessId, header, id);
        for (final line in entry.lines) {
          await _ditto.upsertJournalLine(businessId, id, line);
        }
        return id;
      },
    );
  }

  @override
  Future<void> updateJournalEntry({
    required String businessId,
    required String entryId,
    required JournalEntry entry,
  }) async {
    await _checkStoredEntryIsOpen(businessId, entryId);
    final header = LedgerRowMapper.entryToRow(
      businessId: businessId,
      entry: await _inOpenPeriod(businessId, entry),
      id: entryId,
    );
    await batchWrites(
      businessId: businessId,
      perfLabel: 'books.write_entry',
      writes: () async {
        await _ditto.upsertJournalEntryHeader(businessId, header, entryId);

        final existing = await _ditto.queryCollection(
          'journal_lines',
          'SELECT _id FROM journal_lines WHERE journalEntryId = :entryId',
          {'entryId': entryId},
        );
        for (final row in existing) {
          final id = (row['id'] ?? row['_id']).toString();
          await _ditto.executeUpdate('journal_lines', id, {
            'debit': 0,
            'credit': 0,
          });
        }

        for (final line in entry.lines) {
          await _ditto.upsertJournalLine(businessId, entryId, line);
        }
      },
    );
  }

  @override
  Future<void> reviseJournalEntry({
    required String businessId,
    required String entryId,
    required String memo,
    required List<JournalLine> lines,
    bool totalOnly = false,
  }) async {
    final headers = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE _id = :entryId',
      {'entryId': entryId},
    );
    final stored = await _ditto.queryCollection(
      'journal_lines',
      'SELECT * FROM journal_lines WHERE journalEntryId = :entryId',
      {'entryId': entryId},
    );
    if (headers.firstOrNull?['memo'] == memo &&
        sameAmounts(
          stored.map(LedgerRowMapper.lineFromRow),
          lines,
          totalOnly: totalOnly,
        )) {
      return;
    }
    await _checkStoredEntryIsOpen(businessId, entryId);
    await batchWrites(
      businessId: businessId,
      perfLabel: 'books.write_entry',
      writes: () async {
        await _ditto.executeUpdate('journal_entries', entryId, {'memo': memo});
        // Every stored line first, whatever its id, so none is left behind.
        for (final row in stored) {
          await _ditto.executeUpdate(
            'journal_lines',
            (row['id'] ?? row['_id']).toString(),
            {'debit': 0, 'credit': 0},
          );
        }
        for (final line in lines) {
          await _ditto.upsertJournalLine(businessId, entryId, line);
        }
      },
    );
  }

  @override
  Future<void> cancelJournalEntries({
    required String businessId,
    required String transactionId,
    required String source,
    bool mustExist = false,
  }) async {
    final headers = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE businessId = :businessId '
          'AND transactionId = :transactionId AND source = :source',
      {
        'businessId': businessId,
        'transactionId': transactionId,
        'source': source,
      },
    );
    if (headers.isEmpty) {
      if (!mustExist) return;
      final keys = await transactionIdsByReference(
        businessId: businessId,
        reference: transactionId,
      );
      if (keys.any((k) => isCancelledKey(k, transactionId: transactionId))) {
        return;
      }
      throw const EntryNotSyncedException();
    }

    final periods = await _closedPeriods(businessId);
    final entries = <({String id, String memo, List<String> lineIds})>[];
    for (final row in headers) {
      final id = (row['id'] ?? row['_id']).toString();
      final memo = '${row['memo']}';
      final lines = await _ditto.queryCollection(
        'journal_lines',
        'SELECT * FROM journal_lines WHERE journalEntryId = :entryId',
        {'entryId': id},
      );
      // Headers and lines sync apart. A first try that stopped half way left
      // the amounts uneven too, but it marked the memo.
      final started = memo.startsWith(cancelledMemoMark);
      var net = 0;
      var hasAmounts = false;
      for (final line in lines.map(LedgerRowMapper.lineFromRow)) {
        net += line.dr - line.cr;
        hasAmounts = hasAmounts || line.dr != 0 || line.cr != 0;
      }
      // One already at zero changes no closed month.
      if (!started || hasAmounts) {
        periods.check(
          _parseEntryRowDate(row['entry_date'] ?? row['entryDate']),
        );
      }
      if (!started && (lines.isEmpty || net != 0)) {
        throw const EntryNotSyncedException();
      }
      entries.add((
        id: id,
        memo: started ? memo.substring(cancelledMemoMark.length) : memo,
        lineIds: [for (final l in lines) (l['id'] ?? l['_id']).toString()],
      ));
    }

    await batchWrites(
      businessId: businessId,
      perfLabel: 'books.write_entry',
      writes: () async {
        for (final entry in entries) {
          final cancelled = cancelledEntry(
            entryId: entry.id,
            memo: entry.memo,
            transactionId: transactionId,
          );
          await _ditto.executeUpdate('journal_entries', entry.id, {
            'memo': cancelled.memo,
          });
          for (final id in entry.lineIds) {
            await _ditto.executeUpdate('journal_lines', id, {
              'debit': 0,
              'credit': 0,
            });
          }
          // The key last: trying again after a failure still finds the entry.
          await _ditto.executeUpdate('journal_entries', entry.id, {
            'transactionId': cancelled.transactionId,
            'transaction_id': cancelled.transactionId,
          });
        }
      },
    );
  }

  @override
  Future<List<String>> transactionIdsByReference({
    required String businessId,
    required String reference,
  }) async {
    final rows = await _ditto.queryCollection(
      'journal_entries',
      'SELECT * FROM journal_entries WHERE businessId = :businessId '
          'AND reference = :reference',
      {'businessId': businessId, 'reference': reference},
    );
    return [for (final row in rows) '${row['transactionId']}'];
  }

  @override
  Future<bool> postJournalEntry({
    required String businessId,
    required String entryId,
    bool onlyIfPending = false,
  }) async {
    if (onlyIfPending) {
      await _checkStoredEntryIsOpen(businessId, entryId);
      return _ditto.executeUpdateWhere(
        'journal_entries',
        entryId,
        {'status': 'posted'},
        extraWhere: 'status = :expectedStatus',
        extraArgs: {'expectedStatus': 'pending'},
      );
    }
    await _ditto.executeUpdate('journal_entries', entryId, {
      'status': 'posted',
    });
    return true;
  }

  @override
  Stream<List<BankLine>> watchBankLines({
    required String businessId,
    String bankAccountCode = '1020',
  }) {
    return _ditto
        .watchCollection(
          'bank_statement_lines',
          'SELECT * FROM bank_statement_lines WHERE businessId = :businessId AND bankAccountCode = :code',
          {'businessId': businessId, 'code': bankAccountCode},
        )
        .map((rows) => rows.map(LedgerRowMapper.bankLineFromRow).toList());
  }

  @override
  Future<void> upsertBankLine({
    required String businessId,
    required BankLine line,
    String bankAccountCode = '1020',
    String? id,
    String? matchedJournalEntryId,
    String? matchedEntryNumber,
  }) async {
    await _ditto.upsertBankStatementLine(
      businessId,
      line,
      id: id,
      bankAccountCode: bankAccountCode,
      matchedJournalEntryId: matchedJournalEntryId,
      matchedEntryNumber: matchedEntryNumber,
    );
  }

  @override
  Future<void> clearBankStatementLines({
    required String businessId,
    String bankAccountCode = '1020',
  }) async {
    final rows = await _ditto.queryCollection(
      'bank_statement_lines',
      'SELECT _id FROM bank_statement_lines WHERE businessId = :businessId AND bankAccountCode = :code',
      {'businessId': businessId, 'code': bankAccountCode},
    );
    for (final row in rows) {
      final id = (row['_id'] ?? row['id'])?.toString();
      if (id != null && id.isNotEmpty) {
        await _ditto.deletePartyDoc('bank_statement_lines', id);
      }
    }
  }

  @override
  Future<Map<String, dynamic>?> fetchSettings({
    required String businessId,
  }) async {
    final rows = await _ditto.queryCollection(
      'accounting_settings',
      'SELECT * FROM accounting_settings WHERE businessId = :businessId',
      {'businessId': businessId},
    );
    return rows.isEmpty ? null : rows.first;
  }

  @override
  Future<int> fetchInventoryValue({required String branchId}) async {
    try {
      final stocks = await _ditto.queryCollection(
        'stocks',
        'SELECT * FROM stocks WHERE branchId = :branchId',
        {'branchId': branchId},
      );
      final variantIds = <String>{
        for (final s in stocks)
          if ((s['variantId'] ?? s['variant_id']) case final id?) id.toString(),
      }.toList();
      // One query per chunk of variants, not one per stock row: a shop with
      // thousands of items ran thousands of sequential reads. A stock row may
      // name its variant by `_id` or by the logical `id`, which can differ:
      // `_id` (the indexed key) is tried first, then `id` only for what is
      // still unmatched, and each price is kept under both keys.
      final priceById = <String, int>{};
      for (final field in ['_id', 'id']) {
        final unmatched = [
          for (final id in variantIds)
            if (!priceById.containsKey(id)) id,
        ];
        for (final chunk in _JournalLedgerSource._chunks(unmatched)) {
          final variants = await _ditto.queryCollection(
            'variants',
            'SELECT * FROM variants WHERE $field IN :ids',
            {'ids': chunk},
          );
          for (final v in variants) {
            final price = _int(v['supplyPrice'] ?? v['supply_price']);
            for (final key in {v['_id'], v['id']}) {
              if (key == null || '$key'.isEmpty) continue;
              priceById.putIfAbsent('$key', () => price);
            }
          }
        }
      }
      var total = 0;
      for (final s in stocks) {
        final variantId = s['variantId'] ?? s['variant_id'];
        if (variantId == null) continue;
        final price = priceById[variantId.toString()];
        if (price == null) continue;
        final qty = _int(s['currentStock'] ?? s['current_stock']);
        total += price * qty;
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  static int _int(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.round();
    return int.tryParse(v.toString()) ?? 0;
  }
}

/// A business's journal (headers joined to lines), refreshed at most once per
/// burst of changes and shared by every caller watching that business.
///
/// Before this, every caller ran its own observer. Each observer change
/// decoded every header, re-read every line and ran one more query per orphan
/// line group and per header with no lines; `asyncMap` then queued one such
/// rebuild per change. On a busy till that froze Books.
class _JournalLedgerSource {
  _JournalLedgerSource(this._ditto, this.businessId, this._holds);

  /// How long changes are gathered before one refresh reads them all.
  static const coalesce = Duration(milliseconds: 250);
  static const _maxCoalesce = Duration(seconds: 2);
  Duration _lastLoad = Duration.zero;

  /// Ids per `IN :ids` query.
  static const idsPerQuery = 1000;

  static const _entriesQuery =
      'SELECT * FROM journal_entries '
      'WHERE businessId = :businessId OR business_id = :businessId';
  static const _linesQuery =
      'SELECT * FROM journal_lines '
      'WHERE businessId = :businessId OR business_id = :businessId';

  final AccountingDittoStore _ditto;
  final String businessId;
  final _LedgerWriteHolds _holds;

  /// Callers attached, paused ones included; maintained by the repository.
  int listeners = 0;

  /// Callers attached and not paused. With none, changes are only noted.
  int active = 0;

  /// The journal changed (or a refresh was put off) while every caller was
  /// paused: [latest] is out of date until a read that began after that
  /// succeeds.
  bool get stale => _stale;
  var _stale = false;

  /// Counts the times [latest] went stale, so a read knows whether it began
  /// after the last of them.
  var _staleMark = 0;

  /// [_staleMark] when the read in flight began.
  var _readMark = 0;

  /// A change arrived while a write held the refresh back.
  var _changedWhileHeld = false;
  StreamSubscription<String>? _holdReleases;

  _JournalLedgerSnapshot? latest;

  final _out = StreamController<_JournalLedgerSnapshot>.broadcast();
  final _changes = <StreamSubscription<void>>[];
  final _feedRetries = <Timer>[];
  Timer? _timer;
  Timer? _readRetry;
  var _started = false;
  var _disposed = false;
  var _loading = false;
  var _dirty = false;
  var _failed = false;

  Stream<_JournalLedgerSnapshot> get snapshots => _out.stream;

  void start() {
    if (_started) return;
    _started = true;
    _holdReleases = _holds.released.listen((b) {
      if (b != businessId || !_changedWhileHeld) return;
      _changedWhileHeld = false;
      _schedule();
    });
    // Lines can land after their header: watch both, so an entry's lines
    // show up without waiting for the next header change.
    _watch('journal_entries', _entriesQuery);
    _watch('journal_lines', _linesQuery);
    unawaited(_refresh());
  }

  /// Reads again if the last read failed.
  void retryIfFailed() {
    if (_failed) _schedule();
  }

  /// A caller attached or is back from a pause: catch up on what changed
  /// while nobody followed the journal.
  void resumed() {
    if (!_stale) {
      retryIfFailed();
      return;
    }
    // The read in flight began after the journal went stale: it catches up.
    if (_loading && _readMark == _staleMark) return;
    _schedule();
  }

  void _markStale() {
    _stale = true;
    _staleMark++;
  }

  void _watch(String collection, String query) {
    StreamSubscription<void>? sub;
    sub = _ditto
        .watchChanges(collection, query, {'businessId': businessId})
        .listen(
          (_) => _schedule(),
          onError: (Object e, StackTrace st) {
            debugPrint('[Accounting] ledger change feed error: $e');
            if (_disposed) return;
            // The feed may be dead (a failed observer registration sends
            // nothing more): tell the listeners, then register it again and
            // re-read what it may have missed. The other feed is untouched.
            _out.addError(e, st);
            _changes.remove(sub);
            unawaited(sub?.cancel());
            late final Timer retry;
            retry = Timer(DittoAccountingLedgerRepository.changeFeedRetry, () {
              _feedRetries.remove(retry);
              if (_disposed) return;
              _watch(collection, query);
              _schedule();
            });
            _feedRetries.add(retry);
          },
        );
    _changes.add(sub);
  }

  /// Gathers changes for [coalesce], then refreshes once. Never pushed back
  /// by later changes, so a steady stream of them cannot starve the ledger.
  void _schedule({bool afterBusyRead = false}) {
    if (_disposed) return;
    if (active == 0) {
      _markStale();
      return;
    }
    // A save is mid-write: read once when it is done, not after every line.
    if (_holds.isHeld(businessId)) {
      _changedWhileHeld = true;
      return;
    }
    if (_loading) {
      _dirty = true;
      return;
    }
    // Changes that landed during a read (a ledger syncing in) wait in
    // proportion to how long that read took, so it is not reloaded and mapped
    // back to back on the UI isolate (the first-open Books freeze). Only
    // that case: a lone change still refreshes after [coalesce]. Capped.
    var window = coalesce;
    if (afterBusyRead) {
      final scaled = _lastLoad * 2;
      if (scaled > window)
        window = scaled > _maxCoalesce ? _maxCoalesce : scaled;
    }
    _timer ??= Timer(window, () {
      _timer = null;
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_disposed || _loading) return;
    // Everyone paused since this was scheduled: read when one is back.
    if (active == 0 && latest != null) {
      _markStale();
      return;
    }
    // A timer armed before a save began fires mid-save: read once the save
    // is done instead. The first read still runs, so Books never opens
    // empty because a save happened to be in progress.
    if (latest != null && _holds.isHeld(businessId)) {
      _changedWhileHeld = true;
      return;
    }
    _loading = true;
    _dirty = false;
    _readMark = _staleMark;
    final watch = Stopwatch()..start();
    try {
      final snap = await PerfTrack.track(
        'books.ledger_refresh',
        () => _load(_ditto, businessId),
      );
      _lastLoad = watch.elapsed;
      if (_disposed) return;
      latest = snap;
      _failed = false;
      // Current, unless the journal went stale again during the read.
      if (_readMark == _staleMark) _stale = false;
      _out.add(snap);
    } catch (e, st) {
      _failed = true;
      if (!_disposed) {
        _out.addError(e, st);
        // Recovery alone fires no change: read again while anyone listens
        // (the source is disposed with its last listener).
        _readRetry?.cancel();
        _readRetry = Timer(DittoAccountingLedgerRepository.readRetry, () {
          _readRetry = null;
          retryIfFailed();
        });
      }
    } finally {
      _loading = false;
      if (_dirty) _schedule(afterBusyRead: true);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    await _holdReleases?.cancel();
    _holdReleases = null;
    _readRetry?.cancel();
    _readRetry = null;
    for (final t in _feedRetries) {
      t.cancel();
    }
    _feedRetries.clear();
    for (final c in List.of(_changes)) {
      await c.cancel();
    }
    _changes.clear();
    await _out.close();
  }

  /// Reads the business's ledger with a fixed number of queries per refresh
  /// (plus one per [idsPerQuery] ids when healing).
  static Future<_JournalLedgerSnapshot> _load(
    AccountingDittoStore ditto,
    String businessId,
  ) async {
    final args = <String, dynamic>{'businessId': businessId};
    final entries = await ditto.queryCollection(
      'journal_entries',
      _entriesQuery,
      args,
    );
    final headerById = <String, Map<String, dynamic>>{};
    for (final row in entries) {
      final entryId = (row['id'] ?? row['_id']).toString();
      if (entryId.isNotEmpty) headerById[entryId] = row;
    }

    // Lines are joined to headers by entry id.
    final businessLines = await ditto.queryCollection(
      'journal_lines',
      _linesQuery,
      args,
    );
    final linesByEntry = <String, List<Map<String, dynamic>>>{};
    for (final line in businessLines) {
      final entryId = (line['journalEntryId'] ?? line['journal_entry_id'] ?? '')
          .toString();
      if (entryId.isEmpty) continue;
      linesByEntry.putIfAbsent(entryId, () => []).add(line);
    }

    // Orphan lines (header not under this business yet): find the header by
    // id, else make a minimal one from the deterministic entry id.
    final orphanIds = [
      for (final id in linesByEntry.keys)
        if (!headerById.containsKey(id)) id,
    ];
    if (orphanIds.isNotEmpty) {
      final found = <String, Map<String, dynamic>>{};
      for (final chunk in _chunks(orphanIds)) {
        final rows = await ditto.queryCollection(
          'journal_entries',
          'SELECT * FROM journal_entries WHERE _id IN :ids OR id IN :ids',
          {'ids': chunk},
        );
        for (final row in rows) {
          for (final key in [row['_id'], row['id']]) {
            if (key != null) found.putIfAbsent(key.toString(), () => row);
          }
        }
      }
      for (final id in orphanIds) {
        headerById[id] =
            found[id] ??
            DittoAccountingLedgerRepository._syntheticHeaderFromEntryId(
              id,
              businessId,
            );
      }
    }

    // Headers whose lines carry no business id: look the lines up by entry,
    // camelCase first, then snake_case for the ones still empty.
    final noLines = [
      for (final id in headerById.keys)
        if (linesByEntry[id]?.isNotEmpty != true) id,
    ];
    for (final field in ['journalEntryId', 'journal_entry_id']) {
      final still = [
        for (final id in noLines)
          if (linesByEntry[id]?.isNotEmpty != true) id,
      ];
      if (still.isEmpty) break;
      for (final chunk in _chunks(still)) {
        final rows = await ditto.queryCollection(
          'journal_lines',
          'SELECT * FROM journal_lines WHERE $field IN :ids',
          {'ids': chunk},
        );
        for (final line in rows) {
          final entryId = (line[field] ?? '').toString();
          if (entryId.isEmpty) continue;
          linesByEntry.putIfAbsent(entryId, () => []).add(line);
        }
      }
    }

    // Joining and mapping a long journal is real work: on another isolate
    // once it is big enough to be felt (a first Books open on a till with
    // years of history froze the window mapping it here).
    var size = headerById.length;
    for (final lines in linesByEntry.values) {
      size += lines.length;
    }
    final List<_LedgerRow> rows;
    if (kIsWeb || size < ledgerOffUiMapMinRows) {
      rows = _mapLedgerRows(headerById, linesByEntry);
    } else {
      try {
        rows = await _mapLedgerRowsElsewhere(headerById, linesByEntry);
      } catch (e) {
        debugPrint('[Ledger] map isolate failed, mapping here: $e');
        return _JournalLedgerSnapshot(_mapLedgerRows(headerById, linesByEntry));
      }
    }
    return _JournalLedgerSnapshot(rows);
  }

  static Iterable<List<String>> _chunks(List<String> ids) sync* {
    for (var i = 0; i < ids.length; i += idsPerQuery) {
      yield ids.sublist(
        i,
        i + idsPerQuery > ids.length ? ids.length : i + idsPerQuery,
      );
    }
  }
}

/// Writes in progress per business, shared by every repository on one store.
///
/// Posters build their own repository (`DittoAccountingLedgerRepository(store)`)
/// while the screens watch through another, so the holds live with the store.
class _LedgerWriteHolds {
  static final _byStore = Expando<_LedgerWriteHolds>();

  static _LedgerWriteHolds of(AccountingDittoStore store) =>
      _byStore[store] ??= _LedgerWriteHolds();

  final _depth = <String, int>{};
  final _generation = <String, int>{};
  final _limits = <String, Timer>{};
  final _released = StreamController<String>.broadcast();

  /// Businesses whose hold just ended.
  Stream<String> get released => _released.stream;

  bool isHeld(String businessId) => (_depth[businessId] ?? 0) > 0;

  /// Holds [businessId]'s refresh; returns the token [release] needs.
  /// Nested holds share the outer one's token.
  int hold(String businessId) {
    final depth = _depth[businessId] ?? 0;
    if (depth == 0) {
      final generation = (_generation[businessId] ?? 0) + 1;
      _generation[businessId] = generation;
      _limits[businessId] = Timer(
        DittoAccountingLedgerRepository.writeHoldLimit,
        () => _end(businessId),
      );
    }
    _depth[businessId] = depth + 1;
    return _generation[businessId]!;
  }

  /// Ends one level of the hold [token] belongs to. A token from a hold that
  /// already timed out is ignored, so it never ends a newer one.
  void release(String businessId, int token) {
    if (_generation[businessId] != token) return;
    final depth = (_depth[businessId] ?? 0) - 1;
    if (depth > 0) {
      _depth[businessId] = depth;
      return;
    }
    if (depth == 0) _end(businessId);
  }

  void _end(String businessId) {
    if (_depth.remove(businessId) == null) return;
    _limits.remove(businessId)?.cancel();
    // A timed-out hold's late release must not match the next hold.
    _generation[businessId] = (_generation[businessId] ?? 0) + 1;
    _released.add(businessId);
  }
}

/// From this many header + line rows up, [DittoAccountingLedgerRepository]
/// maps the journal on another isolate.
@visibleForTesting
int ledgerOffUiMapMinRows = 400;

/// [_mapLedgerRows] on a short-lived isolate. A function of its own, so the
/// closure that crosses isolates captures only the two maps and never the
/// Ditto store (or anything else) of the caller's scope.
Future<List<_LedgerRow>> _mapLedgerRowsElsewhere(
  Map<String, Map<String, dynamic>> headerById,
  Map<String, List<Map<String, dynamic>>> linesByEntry,
) => Isolate.run(
  () => _mapLedgerRows(headerById, linesByEntry),
  debugName: 'ledger-map',
);

/// Joins lines to their headers and maps them. Pure and top-level, so it can
/// run on a short-lived isolate: only plain rows go in and plain models come
/// back.
List<_LedgerRow> _mapLedgerRows(
  Map<String, Map<String, dynamic>> headerById,
  Map<String, List<Map<String, dynamic>>> linesByEntry,
) {
  final rows = <_LedgerRow>[];
  for (final entry in headerById.entries) {
    final row = entry.value;
    rows.add(
      _LedgerRow(
        sortId: (row['id'] ?? row['_id'] ?? '').toString(),
        date: DittoAccountingLedgerRepository._parseEntryRowDate(
          row['entry_date'] ?? row['entryDate'],
        ),
        entry: LedgerRowMapper.entryFromRow(
          row,
          (linesByEntry[entry.key] ?? const [])
              .map(LedgerRowMapper.lineFromRow)
              .toList(),
        ),
      ),
    );
  }
  return rows;
}

class _LedgerRow {
  _LedgerRow({required this.sortId, required this.date, required this.entry})
    : _year = date?.year,
      _month = date?.month,
      _day = date?.day;

  /// Tie-break for entries on the same day.
  final String sortId;

  /// Parsed once per refresh; `null` when the row has no usable date.
  final DateTime? date;
  final JournalEntry entry;

  // The calendar day, read once. A local `DateTime(...)` asks the OS for the
  // time-zone offset, and on Windows that is a system call
  // (NtQuerySystemInformation): building four of them per row on every ledger
  // rebuild held the UI isolate for seconds on a real journal.
  final int? _year;
  final int? _month;
  final int? _day;

  /// `yyyymmdd` for ordering and range checks, with a year the data-connector
  /// mis-stored as 1970 remapped onto [anchorYear]; null when undated.
  int? dayKey(int anchorYear) {
    final y = _year;
    if (y == null) return null;
    return _ymd(y >= 2000 ? y : anchorYear, _month!, _day!);
  }
}

int _ymd(int year, int month, int day) => year * 10000 + month * 100 + day;

class _JournalLedgerSnapshot {
  _JournalLedgerSnapshot(this.rows);

  final List<_LedgerRow> rows;

  /// Entries in the range, newest first; same-day entries by id.
  List<JournalEntry> entriesIn({DateTime? startDate, DateTime? endDate}) {
    // Same calendar-day rules as before (undated always in range, 1970 mis-stores remapped
    // onto the period's year), on integers so no row builds a DateTime.
    final startKey = startDate == null
        ? null
        : _ymd(startDate.year, startDate.month, startDate.day);
    final endKey = endDate == null
        ? null
        : _ymd(endDate.year, endDate.month, endDate.day);
    final anchorYear = endDate?.year ?? startDate?.year ?? DateTime.now().year;
    final ranged = startKey != null || endKey != null;
    const undatedKey = 19000101;
    final picked = <(int, _LedgerRow)>[];
    for (final r in rows) {
      final day = r.dayKey(anchorYear);
      if (day == null) {
        // Undated entries always fall in range.
        picked.add((undatedKey, r));
        continue;
      }
      if (ranged) {
        if (startKey != null && day < startKey) continue;
        if (endKey != null && day > endKey) continue;
      }
      picked.add((day, r));
    }
    // Sort on the raw entry date, newest first. Sorting the display string
    // ("Jul 7") would order entries alphabetically by month name. List.sort
    // is not stable, so ties break on the entry id.
    picked.sort((a, b) {
      final byDate = b.$1.compareTo(a.$1);
      if (byDate != 0) return byDate;
      return a.$2.sortId.compareTo(b.$2.sortId);
    });
    return [for (final p in picked) p.$2.entry];
  }
}
