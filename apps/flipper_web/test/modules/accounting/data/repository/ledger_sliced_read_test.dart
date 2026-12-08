import 'dart:convert';

import 'package:flipper_accounting/accounting_ditto_store.dart';
import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/ditto_accounting_ledger_repository.dart';
import 'package:flipper_web/services/ditto_mixins/accounting_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_core_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_rows_off_ui.dart';
import 'package:flipper_web/services/ditto_mixins/shared_change_feeds.dart';
import 'package:flutter_test/flutter_test.dart';

// The ledger reads the business's whole journal through
// `AccountingMixin.queryCollection`, which now fetches big results in slices
// with the UI isolate let run between them. The ledger built from those
// slices must be exactly the ledger built from one read.

class _Item {
  _Item(this.value, this.onFetch);
  final Map<String, dynamic> value;
  final void Function() onFetch;
  String get jsonString {
    onFetch();
    return jsonEncode(value);
  }
}

class _Result {
  _Result(this.items);
  final List<_Item> items;
}

class _Observer {
  Future<void> cancel() async {}
}

/// Answers the ledger's two whole-journal reads by collection. The fixture
/// has no orphan lines and no header without lines, so the healing reads
/// (`… IN :ids`) find nothing.
class _JournalStore {
  _JournalStore(this.collections);
  final Map<String, List<Map<String, dynamic>>> collections;
  final executed = <String>[];

  /// JSON fetched per item; the slices are what the UI isolate pays for.
  var fetched = 0;

  Future<_Result> execute(
    String dql, {
    Map<String, dynamic> arguments = const {},
  }) async {
    executed.add(dql);
    if (dql.contains(' IN :ids')) return _Result(const []);
    final collection = RegExp(r'FROM (\w+)').firstMatch(dql)!.group(1)!;
    return _Result([
      for (final row in collections[collection] ?? const [])
        _Item(row, () => fetched++),
    ]);
  }

  _Observer registerObserver(
    String query, {
    Map<String, dynamic> arguments = const {},
    void Function(dynamic)? onChange,
  }) => _Observer();
}

class _Service extends DittoCore
    with AccountingMixin
    implements AccountingDittoStore {
  _Service(this.fake);
  final _JournalStore? fake;
  @override
  dynamic get changeFeedStore => fake;
  final _feeds = SharedChangeFeeds(linger: Duration.zero);
  @override
  SharedChangeFeeds get changeFeeds => _feeds;
  @override
  bool isReady() => fake != null;
  @override
  bool isCloudReady() => fake != null;
}

const _biz = 'biz-1';

/// [entries] posted sales, each Dr 1010 Cash / Cr 4010 Sales, in December.
Map<String, List<Map<String, dynamic>>> _journal(int entries) {
  final headers = <Map<String, dynamic>>[];
  final lines = <Map<String, dynamic>>[];
  for (var i = 0; i < entries; i++) {
    final id = 'je_${_biz}_t${i.toString().padLeft(4, '0')}_sale';
    final day = (1 + i % 28).toString().padLeft(2, '0');
    headers.add({
      '_id': id,
      'id': id,
      'businessId': _biz,
      'entryNumber': 'JE-$i',
      'memo': 'Sale · $i',
      'status': 'posted',
      'source': 'POS',
      'entryDate': '2026-12-${day}T00:00:00.000',
    });
    final amount = 1000 + i;
    lines
      ..add({
        '_id': '${id}_1010',
        'journalEntryId': id,
        'businessId': _biz,
        'accountCode': '1010',
        'debit': amount,
        'credit': 0,
      })
      ..add({
        '_id': '${id}_4010',
        'journalEntryId': id,
        'businessId': _biz,
        'accountCode': '4010',
        'debit': 0,
        'credit': amount,
      });
  }
  return {'journal_entries': headers, 'journal_lines': lines};
}

/// Debits minus credits per account.
Map<String, int> _totals(Iterable<JournalEntry> entries) {
  final out = <String, int>{};
  for (final e in entries) {
    for (final l in e.lines) {
      out[l.ac] = (out[l.ac] ?? 0) + l.dr - l.cr;
    }
  }
  return out;
}

void main() {
  test('queryCollection returns nothing before Ditto is up', () async {
    expect(
      await _Service(null).queryCollection('journal_lines', 'SELECT 1', {}),
      isEmpty,
    );
  });

  test('a journal read in slices gives the same ledger totals', () async {
    const n = 3 * kDittoFetchBatch;
    final journal = _journal(n);
    final store = _JournalStore(journal);
    final ledger = DittoAccountingLedgerRepository(_Service(store));

    final entries = await ledger
        .watchJournalEntries(businessId: _biz)
        .firstWhere((e) => e.isNotEmpty);

    // Large enough to be fetched in several slices.
    expect(journal['journal_lines']!.length, greaterThan(4 * kDittoFetchBatch));
    expect(store.fetched, n + 2 * n);
    expect(entries, hasLength(n));

    // The fixture's totals: every sale debits cash and credits sales.
    final expected = (n * 1000) + (n * (n - 1) ~/ 2);
    expect(_totals(entries), {'1010': expected, '4010': -expected});

    // The period view picks the same entries out of the sliced read.
    final december = await ledger
        .watchJournalEntries(
          businessId: _biz,
          startDate: DateTime(2026, 12, 1),
          endDate: DateTime(2026, 12, 31),
        )
        .firstWhere((e) => e.isNotEmpty);
    expect(_totals(december), _totals(entries));
  });
}
