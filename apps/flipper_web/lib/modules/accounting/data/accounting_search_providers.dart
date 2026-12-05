import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

/// The debounced query the dropdown searches for.
final accountingSearchQueryProvider = StateProvider.autoDispose<String>(
  (ref) => '',
);

/// Matches for [accountingSearchQueryProvider].
///
/// Only the results dropdown watches this, and it exists only while the
/// dropdown is open. Below the minimum query length it returns before reading
/// any data provider, so an idle search box costs nothing. It reads providers
/// Books already keeps loaded; it starts no query or observer of its own, and
/// it uses the plain chart (not the balance-computing accounts provider).
final accountingSearchResultsProvider =
    Provider.autoDispose<List<AccountingSearchResult>>((ref) {
      final query = ref.watch(accountingSearchQueryProvider);
      if (query.trim().length < accountingSearchMinChars) return const [];
      return searchAccounting(
        query,
        journal: ref.watch(accountingJournalProvider),
        accounts: ref.watch(accountingCoaProvider),
        invoices: ref.watch(accountingInvoicesProvider),
        bills: ref.watch(accountingBillsProvider),
      );
    });
