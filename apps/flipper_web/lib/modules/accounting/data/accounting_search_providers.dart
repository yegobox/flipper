import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

/// The entry a search result asked a list view to show. The view that owns
/// the rows takes it (and sets it back to null), clears any filter hiding the
/// row, scrolls to it and highlights it.
class AccountingFocus {
  const AccountingFocus({required this.kind, required this.key});

  final AccountingSearchKind kind;

  /// `uuid ?? id` of the row (see [AccountingSearchResult.rowKey]).
  final String key;
}

final accountingFocusProvider = StateProvider<AccountingFocus?>((ref) => null);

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
///
/// Customers and suppliers are searched only once something else has already
/// loaded them (Customers/Suppliers or a document editor was opened). Loading
/// them starts Ditto party observers, and registering one blocked the UI for
/// a minute on a busy till, so search never starts them itself.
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
        customers: ref.exists(accountingCustomersProvider)
            ? ref.watch(accountingCustomersProvider)
            : const [],
        suppliers: ref.exists(accountingSuppliersProvider)
            ? ref.watch(accountingSuppliersProvider)
            : const [],
      );
    });
