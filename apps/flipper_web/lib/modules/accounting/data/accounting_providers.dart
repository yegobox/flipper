import 'dart:async';

import 'package:flipper_accounting/accounting_settings.dart';

import 'package:flipper_web/core/analytics/analytics_provider.dart';
import 'package:flipper_web/core/ditto/accounting_cloud_sync.dart';
import 'package:flipper_web/core/supabase_provider.dart';
import 'package:flipper_web/core/user_profile_cache.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flipper_web/modules/accounting/data/accounting_backend_config.dart';
import 'package:flipper_web/modules/accounting/data/accounting_balances.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart'
    show accountingBillsProvider;
import 'package:flipper_web/modules/accounting/data/mapper/ledger_row_mapper.dart';
import 'package:flipper_web/modules/accounting/data/mapper/accounting_transaction_semantics.dart'
    show
        accountingSubTotal,
        accountingTaxAmount,
        isAccountingExpense,
        isAccountingRecognizedTransaction;
import 'package:flipper_web/modules/accounting/data/mapper/transaction_aging.dart';
import 'package:flipper_web/modules/accounting/data/mapper/transaction_to_accounts.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_ledger_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_ledger_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_ledger_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_repository.dart';
import 'package:flipper_web/modules/accounting/data/services/accounting_bootstrap_service.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_balance_service.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_statement_service.dart';
import 'package:flipper_web/modules/accounting/data/services/journal_approval_service.dart';
import 'package:flipper_web/modules/accounting/data/services/vat_position_service.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:intl/intl.dart';

// ─── UI state ────────────────────────────────────────────────────────────────

final accountingViewProvider = StateProvider<AccountingView>(
  (ref) => AccountingView.dashboard,
);

final accountingMobileTabProvider = StateProvider<AccountingMobileTab>(
  (ref) => AccountingMobileTab.snapshot,
);

final composerOpenProvider = StateProvider<bool>((ref) => false);

final journalFilterProvider = StateProvider<JournalFilter>(
  (ref) => JournalFilter.all,
);

final ledgerAccountCodeProvider = StateProvider<String>((ref) => '1020');

final statementsTabProvider = StateProvider<StatementsTab>(
  (ref) => StatementsTab.income,
);

final mobileReportProvider = StateProvider<MobileReportKey?>((ref) => null);

enum ApprovalAction { approve, reject }

final approvalActionsProvider = StateProvider<Map<String, ApprovalAction>>(
  (ref) => {},
);

// What bank reconciliation holds belongs to one business: each of the next four
// starts afresh when another one is opened.

/// Local bank-rec lines (design handoff seed or user edits). Falls back to ledger stream.
final bankRecLocalLinesProvider = StateProvider<List<BankLine>?>((ref) {
  ref.watch(accountingBusinessIdProvider);
  return null;
});

final bankRecFinishedProvider = StateProvider<bool>((ref) {
  ref.watch(accountingBusinessIdProvider);
  return false;
});

/// The ledger account bank reconciliation works on: Bank (1020), or Mobile
/// money (1030), where SMS Bridge MoMo and Airtel Money lines land.
final bankRecAccountCodeProvider = StateProvider<String>((ref) {
  ref.watch(accountingBusinessIdProvider);
  return '1020';
});

/// Metadata (bank name, closing balance, period) from the most recently
/// imported statement — drives the statement-balance KPI card.
final bankStatementMetaProvider = StateProvider<ParsedStatement?>((ref) {
  ref.watch(accountingBusinessIdProvider);
  return null;
});

final bankStatementServiceProvider = Provider<BankStatementService>(
  (ref) => BankStatementService(analytics: ref.watch(productAnalyticsProvider)),
);

final bankBalanceServiceProvider = Provider<BankBalanceService>(
  (ref) => BankBalanceService(),
);

/// Balances the business's bank and MoMo SMS stated (data-connector, owner or
/// Admin only). `null` for anyone else, and when they cannot be read: the
/// balance check then just does not show. Errors are swallowed rather than
/// thrown so Riverpod does not keep retrying a refusal.
final smsBankBalancesProvider = FutureProvider.autoDispose<SmsBalances?>((
  ref,
) async {
  ref.watch(accountingBusinessIdProvider);
  try {
    return await ref.watch(bankBalanceServiceProvider).balances();
  } catch (e) {
    debugPrint('Books: bank SMS balances unavailable: $e');
    return null;
  }
});

final vatPositionServiceProvider = Provider<VatPositionService>(
  (ref) => VatPositionService(),
);

/// Where the business stands on VAT (data-connector): registered or not, and
/// the ledger figure or the estimate. `null` when it cannot be read; the VAT
/// tile then does not show and bills keep booking VAT to 2100 as before.
final booksVatPositionProvider = FutureProvider.autoDispose<BooksVatPosition?>((
  ref,
) async {
  ref.watch(accountingBusinessIdProvider);
  try {
    return await ref.watch(vatPositionServiceProvider).position();
  } catch (e) {
    debugPrint('Books: VAT position unavailable: $e');
    return null;
  }
});

/// Books' per-business accounting settings in Ditto.
final accountingSettingsStoreProvider = Provider<AccountingSettingsStore>(
  (ref) => AccountingSettingsStore(ref.watch(dittoServiceProvider)),
);

/// Saves Books' "Registered for VAT" setting for the business (Ditto
/// `accounting_settings/as_<businessId>`), then refreshes the position.
final setBooksVatRegisteredProvider = Provider<Future<void> Function(bool)>((
  ref,
) {
  return (registered) async {
    final businessId = ref.read(accountingBusinessIdProvider);
    await ref
        .read(accountingSettingsStoreProvider)
        .setVatRegistered(businessId: businessId, registered: registered);
    ref.invalidate(booksVatPositionProvider);
  };
});

/// Low-balance alert levels by account code (owner or Admin only).
final smsBalanceAlertsProvider =
    FutureProvider.autoDispose<Map<String, SmsBalanceAlert>>((ref) async {
      ref.watch(accountingBusinessIdProvider);
      try {
        return await ref.watch(bankBalanceServiceProvider).alerts();
      } catch (e) {
        debugPrint('Books: balance alert levels unavailable: $e');
        return const {};
      }
    });

final journalApprovalServiceProvider = Provider<JournalApprovalService>(
  (ref) =>
      JournalApprovalService(analytics: ref.watch(productAnalyticsProvider)),
);

final accountingBootstrapServiceProvider = Provider<AccountingBootstrapService>(
  (ref) => AccountingBootstrapService(),
);

final coaTypeFilterProvider = StateProvider<AccountType?>((ref) => null);

final journalSourceFilterProvider = StateProvider<String?>((ref) => null);

final notificationsReadProvider = StateProvider<bool>((ref) => false);

// ─── Data layer ───────────────────────────────────────────────────────────────

/// Override in tests; at runtime reads [--dart-define=ACCOUNTING_BACKEND=…].
final accountingBackendStrategyProvider = Provider<AccountingBackendStrategy>(
  (ref) => AccountingBackendConfig.strategy,
);

final accountingUseDittoForTransactionsProvider = Provider<bool>((ref) {
  ref.watch(dittoReadyProvider);
  return AccountingBackendConfig.useDitto(
    strategy: ref.watch(accountingBackendStrategyProvider),
    dittoReady: ref.watch(dittoReadyProvider),
    layer: AccountingDataLayer.transactions,
  );
});

final accountingUseDittoForLedgerProvider = Provider<bool>((ref) {
  ref.watch(dittoReadyProvider);
  return AccountingBackendConfig.useDitto(
    strategy: ref.watch(accountingBackendStrategyProvider),
    dittoReady: ref.watch(dittoReadyProvider),
    layer: AccountingDataLayer.ledger,
  );
});

/// Branch key for transaction queries.
/// Ditto POS documents use [Branch.id] (UUID); Supabase uses [Branch.serverId].
final accountingBranchIdProvider = Provider<String>((ref) {
  final branch = ref.watch(selectedBranchProvider);
  if (branch == null) return '';
  final useDitto = ref.watch(accountingUseDittoForTransactionsProvider);
  return useDitto ? branch.id : branch.serverId.toString();
});

final accountingBusinessIdProvider = Provider<String>((ref) {
  final business = ref.watch(selectedBusinessProvider);
  return business?.id ?? '';
});

final accountingDateRangeProvider = StateProvider<(DateTime, DateTime)>((ref) {
  final now = DateTime.now();
  // End at the LAST day of the current month, not `now`. `now` is captured once
  // at provider init, so on a long-running session it goes stale and silently
  // filters out entries dated after the app was opened (e.g. a sale made today
  // when the app was opened days ago). Month-end matches the period picker
  // (accounting_topbar.dart) and always includes the rest of the current month.
  return (
    DateTime(now.year, now.month, 1),
    DateTime(now.year, now.month + 1, 0),
  );
});

final accountingRepositoryProvider = Provider<AccountingRepository>((ref) {
  final strategy = ref.watch(accountingBackendStrategyProvider);
  if (strategy == AccountingBackendStrategy.ditto) {
    debugPrint('[Accounting] transactions repository → ditto');
    return DittoAccountingRepository(ref.watch(dittoServiceProvider));
  }
  debugPrint('[Accounting] transactions repository → supabase');
  return SupabaseAccountingRepository(ref.watch(supabaseProvider));
});

final accountingLedgerRepositoryProvider = Provider<AccountingLedgerRepository>(
  (ref) {
    final strategy = ref.watch(accountingBackendStrategyProvider);
    if (strategy == AccountingBackendStrategy.ditto) {
      debugPrint('[Accounting] ledger repository → ditto');
      return DittoAccountingLedgerRepository(ref.watch(dittoServiceProvider));
    }
    debugPrint('[Accounting] ledger repository → supabase');
    return SupabaseAccountingLedgerRepository(ref.watch(supabaseProvider));
  },
);

Completer<bool>? _accountingBootstrapInFlight;

/// The scope ([_accountingBootstrapScope]) [_accountingBootstrapInFlight]
/// bootstraps. A run for another scope never shares its future.
String _accountingBootstrapInFlightScope = '';
String _accountingBootstrapScopeKey = '';

String _accountingBootstrapScope(String businessId, String branchId) =>
    '$businessId|$branchId';

void _ensureAccountingBootstrapScope(String businessId, String branchId) {
  final scope = _accountingBootstrapScope(businessId, branchId);
  if (scope == _accountingBootstrapScopeKey) return;
  _accountingBootstrapScopeKey = scope;
  resetAccountingCloudSubscriptionKeys();
  debugPrint(
    '[Accounting] bootstrap scope changed → businessId=$businessId branchId=$branchId',
  );
}

/// [_scheduleAccountingReplicationRefresh], for tests: the path that calls it
/// waits out two real-clock COA polls (35 s).
@visibleForTesting
void scheduleAccountingReplicationRefreshForTest(Ref ref) =>
    _scheduleAccountingReplicationRefresh(ref);

/// Re-invalidates Books streams after slow web replication (dart2wasm DQL lag).
void _scheduleAccountingReplicationRefresh(Ref ref) {
  // One refresh, not three: each one re-registers every unshared observer.
  for (final delay in const [20]) {
    unawaited(
      Future<void>.delayed(Duration(seconds: delay), () {
        if (!ref.mounted) return;
        debugPrint(
          '[Accounting] delayed stream refresh after replication wait (+${delay}s)',
        );
        invalidateAccountingDataStreams(ref);
      }),
    );
  }
}

/// Blocks until [dittoReadyProvider] is true (or times out).
Future<bool> waitForAccountingDittoReady(
  Ref ref, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  if (ref.read(dittoReadyProvider)) return true;
  final deadline = DateTime.now().add(timeout);
  while (!ref.read(dittoReadyProvider)) {
    if (!ref.mounted || DateTime.now().isAfter(deadline)) {
      return false;
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return true;
}

/// Fire-and-forget server bootstrap when business context is known (login/restore).
void kickoffAccountingBootstrap(WidgetRef ref, String businessId) {
  // Capture the container now: `WidgetRef` is not a `Ref`, and the offline
  // callback may fire after this widget is gone.
  final container = ProviderScope.containerOf(ref.context, listen: false);
  kickoffAccountingServerBootstrap(
    ref.read(accountingBootstrapServiceProvider),
    businessId,
    onOffline: () =>
        unawaited(coaFallbackSeedInContainer(container, businessId)),
  );
}

/// Same as [kickoffAccountingBootstrap] for [Ref] callbacks (restore provider).
void kickoffAccountingBootstrapFromRef(Ref ref, String businessId) {
  final container = ref.container;
  kickoffAccountingServerBootstrap(
    ref.read(accountingBootstrapServiceProvider),
    businessId,
    onOffline: () =>
        unawaited(coaFallbackSeedInContainer(container, businessId)),
  );
}

void kickoffAccountingServerBootstrap(
  AccountingBootstrapService service,
  String businessId, {
  void Function()? onOffline,
}) {
  if (businessId.isEmpty) return;
  unawaited(
    service
        .ensureBusinessReady(businessId)
        .then(
          (r) => debugPrint(
            '[Accounting] server bootstrap kickoff OK '
            'businessId=$businessId seeded=${r.seeded} '
            'alreadyReady=${r.alreadyReady}',
          ),
        )
        .catchError((Object e) {
          debugPrint(
            '[Accounting] server bootstrap kickoff failed '
            '(continuing with Ditto poll): $e',
          );
          onOffline?.call();
        }),
  );
}

/// Postgres + local Ditto seed when server bootstrap or replication did not
/// deliver COA rows (common on localhost without data-connector).
Future<void> ensureCoaFallbackSeed(Ref ref, String businessId) =>
    coaFallbackSeedInContainer(ref.container, businessId);

/// Container-based variant of [ensureCoaFallbackSeed] — safe to call from
/// widget callbacks that outlive their `WidgetRef` (offline bootstrap retry).
Future<void> coaFallbackSeedInContainer(
  ProviderContainer container,
  String businessId,
) async {
  if (businessId.isEmpty) return;

  try {
    // dart format off
    await SupabaseAccountingLedgerRepository(container.read(supabaseProvider))
        .ensureSeeded(businessId: businessId);
    debugPrint(
      '[Accounting] Supabase COA fallback OK businessId=$businessId',
    );
    // dart format on
  } catch (e) {
    debugPrint('[Accounting] Supabase COA fallback failed: $e');
  }

  try {
    await container
        .read(accountingLedgerRepositoryProvider)
        .ensureSeeded(businessId: businessId);
    debugPrint('[Accounting] Ditto COA fallback OK businessId=$businessId');
  } catch (e) {
    debugPrint('[Accounting] Ditto COA fallback failed: $e');
  }

  invalidateAccountingDataStreamsInContainer(container);
}

/// Ditto subscriptions + COA replication wait. Uses [ref.read] only — safe to call from
/// providers without triggering same-frame rebuild loops.
///
/// True once the chart is settled: it replicated, or this run seeded it after
/// the poll timed out. The caller seeds only when this is false, which is
/// never before the poll is over.
Future<bool> runAccountingPostSyncBootstrap(Ref ref) async {
  if (ref.read(accountingBackendStrategyProvider) !=
      AccountingBackendStrategy.ditto) {
    return false;
  }

  final businessId = ref.read(accountingBusinessIdProvider);
  final branchId = ref.read(accountingBranchIdProvider);
  final scope = _accountingBootstrapScope(businessId, branchId);

  // A rebuild for the same scope shares the run in flight. A run for another
  // scope (business or branch switch) is not this one's to wait for.
  final inFlight = _accountingBootstrapInFlight;
  if (inFlight != null && _accountingBootstrapInFlightScope == scope) {
    return inFlight.future;
  }

  final completer = Completer<bool>();
  _accountingBootstrapInFlight = completer;
  _accountingBootstrapInFlightScope = scope;

  var settled = false;
  try {
    if (businessId.isEmpty) return false;

    _ensureAccountingBootstrapScope(businessId, branchId);
    final instance = accountingBootstrapDitto(ref);
    if (instance == null) return false;
    // Read now: a rebuild during the wait unmounts [ref], and the server
    // call below still runs.
    final bootstrapService = ref.read(accountingBootstrapServiceProvider);

    // Paint the first Books frame before any synchronous Ditto call.
    if (accountingFirstFrameYield > Duration.zero) {
      await Future<void>.delayed(accountingFirstFrameYield);
    }

    // Registered whether or not [ref] survived the wait: a rebuild during it
    // shares this run's future and registers nothing itself. The
    // subscriptions are process-wide, deduped by key, and need no [ref].
    // Not for a scope switched away from during the wait: that switch
    // cleared the keys, and its own run subscribes for the new scope.
    if (_accountingBootstrapScopeKey != scope) return false;
    await ensureAccountingCloudSubscriptions(
      ditto: instance,
      businessId: businessId,
      branchId: branchId.isEmpty ? null : branchId,
    );

    // The server call and the COA poll need no [ref], so they run even if a
    // rebuild unmounted it: the run sharing this future must not seed a
    // chart that is still replicating.
    try {
      await bootstrapService
          .ensureBusinessReady(businessId)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              debugPrint(
                '[Accounting] bootstrap HTTP slow — continuing with Ditto COA poll',
              );
              return const BootstrapAccountingResult(
                seeded: false,
                alreadyReady: false,
              );
            },
          );
    } catch (e) {
      debugPrint(
        '[Accounting] bootstrap HTTP failed — continuing with Ditto COA poll: $e',
      );
    }

    final coaReady = await waitForChartOfAccountsReplication(
      ditto: instance,
      businessId: businessId,
    );
    settled = coaReady;

    // Seeding and refreshing need a live [ref]. A rebuilt provider seeds
    // itself if the chart did not arrive (see the return value).
    if (!ref.mounted) return coaReady;

    if (!coaReady) {
      debugPrint(
        '[Accounting] COA not visible after poll — running fallback seed',
      );
      await ensureCoaFallbackSeed(ref, businessId);
      final afterSeed = await waitForChartOfAccountsReplication(
        ditto: instance,
        businessId: businessId,
        timeout: const Duration(seconds: 20),
      );
      if (!afterSeed) {
        debugPrint(
          '[Accounting] COA still empty after fallback — scheduling refresh',
        );
        _scheduleAccountingReplicationRefresh(ref);
      }
    }

    invalidateAccountingDataStreams(ref);
    debugPrint('[Accounting] post-sync bootstrap complete');
    return settled = true;
  } catch (e, st) {
    if (!completer.isCompleted) completer.completeError(e, st);
    rethrow;
  } finally {
    if (!completer.isCompleted) completer.complete(settled);
    if (identical(_accountingBootstrapInFlight, completer)) {
      _accountingBootstrapInFlight = null;
    }
  }
}

/// How long the first Books frame gets to paint before Ditto work starts.
/// The shell builds this provider in its first frame, and the subscriptions
/// below are synchronous UI-thread calls: started at once, the window opened
/// frozen.
@visibleForTesting
Duration accountingFirstFrameYield = const Duration(milliseconds: 250);

/// The Ditto handle Books bootstraps against, or null before Ditto opens.
/// `dynamic`, like [ensureAccountingCloudSubscriptions]'s `ditto`, so tests
/// can pass a fake: [Ditto] is a final class.
@visibleForTesting
dynamic Function(Ref ref) accountingBootstrapDitto = (ref) =>
    ref.read(dittoServiceProvider).dittoInstance;

/// Retries a failed Books bootstrap up to three times, 2 s, 4 s then 8 s
/// apart. A transient Ditto or HTTP error must not leave Books in error until
/// a restart, but an endless retry loop re-registered observers on the UI
/// thread.
@visibleForTesting
Duration? accountingBootstrapRetry(int retryCount, Object error) =>
    retryCount < 3 ? Duration(seconds: 2 << retryCount) : null;

/// Fast gate: subscriptions, server bootstrap, COA replication (not journals).
final accountingCoaBootstrapProvider = FutureProvider<void>(
  _bootstrapAccountingCoa,
  retry: accountingBootstrapRetry,
);

Future<void> _bootstrapAccountingCoa(Ref ref) async {
  await ref.read(selectedBusinessRestoreProvider.future);

  ref.watch(dittoReadyProvider);
  final businessId = ref.watch(accountingBusinessIdProvider);
  final branchId = ref.watch(accountingBranchIdProvider);
  if (businessId.isEmpty) return;

  debugPrint(
    '[Accounting] COA bootstrap scheduled '
    'businessId=$businessId branchId=${branchId.isEmpty ? "(none)" : branchId} '
    'branch=${ref.read(selectedBranchProvider)?.name ?? "(none)"}',
  );

  final strategy = ref.read(accountingBackendStrategyProvider);
  if (strategy == AccountingBackendStrategy.ditto) {
    if (!ref.read(dittoReadyProvider)) {
      if (!await waitForAccountingDittoReady(
        ref,
        timeout: const Duration(seconds: 30),
      )) {
        debugPrint('[Accounting] COA bootstrap aborted — Ditto not ready');
        return;
      }
    }
    try {
      final settled = await runAccountingPostSyncBootstrap(ref);
      final coaCount = ref.read(accountingCoaProvider).length;
      // Not when the chart replicated but the stream has yet to emit it: a
      // seed then writes default rows over the business's own accounts.
      if (!settled && coaCount == 0) {
        debugPrint(
          '[Accounting] COA stream still empty after bootstrap — retrying fallback',
        );
        await ensureCoaFallbackSeed(ref, businessId);
      }
      debugPrint(
        '[Accounting] COA bootstrap OK (businessId=$businessId coa=$coaCount)',
      );
    } catch (e, st) {
      debugPrint('[Accounting] COA bootstrap FAILED: $e\n$st');
      rethrow;
    }
  } else {
    try {
      // dart format off
      await ref.read(accountingLedgerRepositoryProvider).ensureSeeded(
            businessId: businessId,
          );
      // dart format on
      debugPrint(
        '[Accounting] ensureSeeded OK (businessId=$businessId via supabase)',
      );
    } catch (e, st) {
      debugPrint('[Accounting] ensureSeeded FAILED: $e\n$st');
      rethrow;
    }
  }

  await Future<void>.delayed(Duration.zero);
  if (!ref.mounted) return;

  // Debug only: it reads every journal status and every transaction id in the
  // branch just to log counts, which on a busy till is seconds of Ditto work
  // each time Books opens.
  if (kDebugMode) await logAccountingStartupDiagnostics(ref);
}

/// Background journal replication after the shell is visible.
final accountingJournalReplicationProvider = FutureProvider<void>((ref) async {
  await ref.read(accountingCoaBootstrapProvider.future);

  if (ref.read(accountingBackendStrategyProvider) !=
      AccountingBackendStrategy.ditto) {
    return;
  }
  if (!ref.read(dittoReadyProvider)) return;

  final businessId = ref.read(accountingBusinessIdProvider);
  if (businessId.isEmpty) return;

  final instance = ref.read(dittoServiceProvider).dittoInstance;
  if (instance == null) return;

  final journalReady = await waitForJournalEntriesInDitto(
    ditto: instance,
    businessId: businessId,
    timeout: kIsWeb ? const Duration(seconds: 15) : const Duration(seconds: 45),
  );
  if (!journalReady) {
    debugPrint(
      '[Accounting] journal_entries not visible yet — scheduling delayed refresh',
    );
    _scheduleAccountingReplicationRefresh(ref);
  } else {
    invalidateAccountingDataStreams(ref);
  }
});

/// Registers Ditto subscriptions, waits for COA replication, logs diagnostics.
/// @deprecated Prefer [accountingCoaBootstrapProvider].
final accountingPostSyncBootstrapProvider = accountingCoaBootstrapProvider;

/// @deprecated Use [accountingPostSyncBootstrapProvider].
final accountingDittoSyncProvider = Provider<void>((ref) {
  ref.watch(accountingPostSyncBootstrapProvider);
});

// ─── Raw data streams ────────────────────────────────────────────────────────

Stream<List<T>> _accountingEmptyStream<T>() => Stream.value(<T>[]);

final rawTransactionStreamProvider = StreamProvider<List<Map<String, dynamic>>>(
  (ref) {
    if (ref.watch(accountingBackendStrategyProvider) ==
            AccountingBackendStrategy.ditto &&
        !ref.watch(dittoReadyProvider)) {
      return _accountingEmptyStream<Map<String, dynamic>>();
    }
    final repo = ref.watch(accountingRepositoryProvider);
    final branchId = ref.watch(accountingBranchIdProvider);
    final (start, end) = ref.watch(accountingDateRangeProvider);
    return repo.watchTransactions(
      branchId: branchId,
      startDate: start,
      endDate: end,
    );
  },
);

final rawTransactionItemsProvider = FutureProvider<List<Map<String, dynamic>>>((
  ref,
) async {
  final txns = ref.watch(rawTransactionStreamProvider).value ?? [];
  final ids = txns
      .map((t) => (t['id'] ?? t['_id'] ?? '').toString())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList();
  if (ids.isEmpty) return [];
  return ref
      .watch(accountingRepositoryProvider)
      .fetchTransactionItems(transactionIds: ids);
});

// ─── Ledger streams ──────────────────────────────────────────────────────────

final chartOfAccountsStreamProvider = StreamProvider<List<Account>>((ref) {
  if (ref.watch(accountingBackendStrategyProvider) ==
          AccountingBackendStrategy.ditto &&
      !ref.watch(dittoReadyProvider)) {
    return _accountingEmptyStream<Account>();
  }
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return _accountingEmptyStream<Account>();
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .watchChartOfAccounts(businessId: businessId)
      // An unchanged chart must not recompute every balance built on it.
      .distinctUntilError(accountsEqual);
});

final journalEntriesStreamProvider = StreamProvider<List<JournalEntry>>((ref) {
  if (ref.watch(accountingBackendStrategyProvider) ==
          AccountingBackendStrategy.ditto &&
      !ref.watch(dittoReadyProvider)) {
    return _accountingEmptyStream<JournalEntry>();
  }
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return _accountingEmptyStream<JournalEntry>();
  final (start, end) = ref.watch(accountingDateRangeProvider);
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .watchJournalEntries(
        businessId: businessId,
        startDate: start,
        endDate: end,
      )
      // A re-emitted journal with the same content must not recompute the
      // opening balances, account balances and reports built on it.
      .distinctUntilError(journalEntriesEqual);
});

/// Every journal entry dated up to the end of the selected period: the period
/// itself plus everything before it. Same repository call and end date as
/// [journalEntriesStreamProvider], so the two agree on every entry's date and
/// the entries before the period are exactly the difference.
final journalEntriesThroughPeriodEndProvider =
    StreamProvider<List<JournalEntry>>((ref) {
      if (ref.watch(accountingBackendStrategyProvider) ==
              AccountingBackendStrategy.ditto &&
          !ref.watch(dittoReadyProvider)) {
        return _accountingEmptyStream<JournalEntry>();
      }
      final businessId = ref.watch(accountingBusinessIdProvider);
      if (businessId.isEmpty) return _accountingEmptyStream<JournalEntry>();
      final (_, end) = ref.watch(accountingDateRangeProvider);
      return ref
          .watch(accountingLedgerRepositoryProvider)
          .watchJournalEntries(businessId: businessId, endDate: end)
          .distinctUntilError(journalEntriesEqual);
    });

/// The business's journal entries dated up to [endDate] (every one when it is
/// null), whatever period Books shows. Empty until Ditto is ready.
Stream<List<JournalEntry>> _unscopedJournalEntries(
  Ref ref, {
  DateTime? endDate,
}) {
  if (ref.watch(accountingBackendStrategyProvider) ==
          AccountingBackendStrategy.ditto &&
      !ref.watch(dittoReadyProvider)) {
    return _accountingEmptyStream<JournalEntry>();
  }
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return _accountingEmptyStream<JournalEntry>();
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .watchJournalEntries(businessId: businessId, endDate: endDate)
      .distinctUntilError(journalEntriesEqual);
}

/// Every journal entry dated up to today, whatever period is selected: the
/// ledger as of the day Record expense posts a PAYE or RSSB payment.
final journalEntriesThroughTodayProvider =
    StreamProvider.autoDispose<List<JournalEntry>>(
      (ref) => _unscopedJournalEntries(ref, endDate: DateTime.now()),
    );

/// Entries waiting for approval, from every period. Record expense nets the
/// PAYE / RSSB payments among them out of what is owed, so one still pending
/// from an earlier month is not paid again.
final pendingJournalEntriesProvider =
    StreamProvider.autoDispose<List<JournalEntry>>(
      (ref) => _unscopedJournalEntries(ref).map(
        (all) => [
          for (final e in all)
            if (e.status == JournalStatus.pending) e,
        ],
      ),
    );

final bankLinesStreamProvider = StreamProvider<List<BankLine>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return _accountingEmptyStream<BankLine>();
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .watchBankLines(
        businessId: businessId,
        bankAccountCode: ref.watch(bankRecAccountCodeProvider),
      );
});

// ─── Auto-poster (transaction → journal) ─────────────────────────────────────

// Journal posting now happens server-side in data-connector (it listens on
// completed transactions and posts the full balanced entry — revenue, VAT,
// cash/AR, COGS — plus loan repayments). The client no longer posts entries, so
// this provider is a no-op kept for compatibility with existing watchers.
// `TransactionJournalPoster` (flipper_accounting) is retained for tests only.
final accountingAutoPosterProvider = Provider<void>((ref) {});

// ─── Derived accounting data ─────────────────────────────────────────────────

final accountingCoaProvider = Provider<List<Account>>((ref) {
  return ref.watch(chartOfAccountsStreamProvider).value ?? [];
});

final accountingJournalProvider = Provider<List<JournalEntry>>((ref) {
  return ref.watch(journalEntriesStreamProvider).value ?? [];
});

/// What each account carried into the selected period, from posted entries
/// dated before it (see [openingBalances]). Empty until both journal streams
/// have loaded, so a half-loaded pair never moves period entries into the
/// opening.
final accountingOpeningBalancesProvider = Provider<Map<String, int>>((ref) {
  final coa = ref.watch(accountingCoaProvider);
  final period = ref.watch(journalEntriesStreamProvider).value;
  final throughEnd = ref.watch(journalEntriesThroughPeriodEndProvider).value;
  if (coa.isEmpty || period == null || throughEnd == null) return const {};
  return openingBalances(
    coa,
    entriesBeforePeriod(throughPeriodEnd: throughEnd, period: period),
  );
});

final accountingAccountsProvider = Provider<List<Account>>((ref) {
  final coa = ref.watch(accountingCoaProvider);
  final journal = ref.watch(accountingJournalProvider);
  if (coa.isEmpty) return coa;
  return accountsWithBalances(
    coa,
    journal,
    opening: ref.watch(accountingOpeningBalancesProvider),
  );
});

/// The General ledger's rows for the selected account, oldest first with a
/// running balance. Recomputed only when the account, the chart or the
/// journal changes, not on every rebuild of the view.
final generalLedgerPostingsProvider = Provider<List<GlPosting>>((ref) {
  return generalLedgerPostings(
    ref.watch(ledgerAccountCodeProvider),
    ref.watch(accountingJournalProvider),
    ref.watch(accountingAccountsProvider),
  );
});

final accountingIncomeStatementProvider = Provider<IncomeStatementResult>(
  (ref) => incomeStatement(ref.watch(accountingAccountsProvider)),
);

final accountingTrendProvider = Provider<List<TrendPoint>>((ref) {
  final txns = ref.watch(rawTransactionStreamProvider).value ?? [];
  return TransactionToAccounts.toTrend(txns);
});

final accountingCashBankTotalProvider = Provider<int>((ref) {
  return TransactionToAccounts.cashAndBankTotal(
    ref.watch(accountingAccountsProvider),
  );
});

/// Cash, Mobile money and Bank separately; they add up to
/// [accountingCashBankTotalProvider].
final accountingLiquidBalancesProvider =
    Provider<List<({String code, int bal})>>((ref) {
      return TransactionToAccounts.liquidBalances(
        ref.watch(accountingAccountsProvider),
      );
    });

final accountingInventoryValueProvider = FutureProvider<int>((ref) async {
  if (ref.watch(accountingBackendStrategyProvider) ==
          AccountingBackendStrategy.ditto &&
      !ref.watch(dittoReadyProvider)) {
    return 0;
  }
  final branchId = ref.watch(accountingBranchIdProvider);
  if (branchId.isEmpty) return 0;
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .fetchInventoryValue(branchId: branchId);
});

/// Open receivables/payables are balances, not period flows: a loan from a
/// prior month is still owed today. Aging therefore reads ALL finalized
/// transactions for the branch, ignoring the selected accounting period.
final rawAllTransactionsStreamProvider =
    StreamProvider<List<Map<String, dynamic>>>((ref) {
      if (ref.watch(accountingBackendStrategyProvider) ==
              AccountingBackendStrategy.ditto &&
          !ref.watch(dittoReadyProvider)) {
        return const Stream.empty();
      }
      final repo = ref.watch(accountingRepositoryProvider);
      final branchId = ref.watch(accountingBranchIdProvider);
      // Aging reads only what is still owed: open receivables and payables.
      return repo.watchTransactions(branchId: branchId, openBalancesOnly: true);
    });

final accountingArAgingProvider = Provider<List<AgingRow>>((ref) {
  final txns = ref.watch(rawAllTransactionsStreamProvider).value ?? [];
  return deriveArAging(txns);
});

/// What the business owes: open bills first (the pay-later record), then any
/// legacy expense transactions left with a remaining balance.
final accountingApAgingProvider = Provider<List<AgingRow>>((ref) {
  final txns = ref.watch(rawAllTransactionsStreamProvider).value ?? [];
  return [
    ...deriveApAgingFromBills(ref.watch(accountingBillsProvider)),
    ...deriveApAging(txns),
  ];
});

final accountingVatProvider = Provider<VatInfo?>((ref) {
  final txns = ref.watch(rawTransactionStreamProvider).value ?? [];
  final settings = ref.watch(accountingSettingsProvider).value;

  var outputVat = 0;
  var inputVat = 0;
  var totalSalesVatInclusive = 0;
  for (final t in txns) {
    if (!isAccountingRecognizedTransaction(t)) continue;
    final tax = accountingTaxAmount(t);
    final isExpense = isAccountingExpense(t);
    if (isExpense) {
      inputVat += tax;
    } else {
      outputVat += tax;
      totalSalesVatInclusive += accountingSubTotal(t) + tax;
    }
  }

  if (outputVat == 0 && inputVat == 0) return null;

  final (_, end) = ref.watch(accountingDateRangeProvider);
  final dueDay =
      _rawInt(settings?['vat_due_day'] ?? settings?['vatDueDay']) == 0
      ? 15
      : _rawInt(settings?['vat_due_day'] ?? settings?['vatDueDay']);
  final dueMonth = DateTime(end.year, end.month + 1, dueDay);
  final dueLabel = DateFormat('d MMM yyyy').format(dueMonth);

  return LedgerRowMapper.settingsToVat(
    settings,
    outputVat: outputVat,
    inputVat: inputVat,
    totalSalesVatInclusive: totalSalesVatInclusive,
    dueDateLabel: dueLabel,
  );
});

final accountingBankLinesProvider = Provider<List<BankLine>>((ref) {
  final local = ref.watch(bankRecLocalLinesProvider);
  if (local != null) return local;
  return ref.watch(bankLinesStreamProvider).value ?? [];
});

final accountingSettingsProvider = FutureProvider<Map<String, dynamic>?>((
  ref,
) async {
  if (ref.watch(accountingBackendStrategyProvider) ==
          AccountingBackendStrategy.ditto &&
      !ref.watch(dittoReadyProvider)) {
    return null;
  }
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return null;
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .fetchSettings(businessId: businessId);
});

// ─── Context metadata ────────────────────────────────────────────────────────

final accountingFiscalYearLabelProvider = Provider<String>((ref) {
  final (_, end) = ref.watch(accountingDateRangeProvider);
  return 'FY ${end.year}';
});

final accountingPeriodLabelProvider = Provider<String>((ref) {
  final (_, end) = ref.watch(accountingDateRangeProvider);
  return DateFormat('MMM yyyy').format(end);
});

final accountingCurrencyProvider = Provider<String>((ref) {
  final business = ref.watch(selectedBusinessProvider);
  final c = business?.currency ?? '';
  return c.isNotEmpty ? c : 'RWF';
});

final accountingUserNameProvider = Provider<String>((ref) {
  final profile = ref.watch(userProfileCacheProvider);
  if (profile == null) return '';
  if (profile.tenants.isNotEmpty &&
      profile.tenants.first.businesses.isNotEmpty) {
    final fn = profile.tenants.first.businesses.first.fullName;
    if (fn.isNotEmpty) return fn;
  }
  return profile.phoneNumber;
});

final accountingUserRoleProvider = Provider<String>((ref) {
  final profile = ref.watch(userProfileCacheProvider);
  if (profile != null && profile.tenants.isNotEmpty) {
    return profile.tenants.first.type;
  }
  return '';
});

final pendingCountProvider = Provider<int>((ref) {
  final journal = ref.watch(accountingJournalProvider);
  return pendingJournalCount(journal);
});

final accountingLoadingProvider = Provider<bool>((ref) {
  return ref.watch(rawTransactionStreamProvider).isLoading ||
      ref.watch(chartOfAccountsStreamProvider).isLoading ||
      ref.watch(journalEntriesStreamProvider).isLoading;
});

int _rawInt(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.round();
  return int.tryParse(v.toString()) ?? 0;
}

/// Refreshes Ditto-backed accounting streams after replication / COA seed.
void invalidateAccountingDataStreams(Ref ref) =>
    invalidateAccountingDataStreamsInContainer(ref.container);

/// Container-based variant of [invalidateAccountingDataStreams] for widget
/// callbacks that only hold a `WidgetRef` (which is not a `Ref`).
void invalidateAccountingDataStreamsInContainer(ProviderContainer container) {
  container.invalidate(rawTransactionStreamProvider);
  container.invalidate(rawTransactionItemsProvider);
  container.invalidate(rawAllTransactionsStreamProvider);
  container.invalidate(chartOfAccountsStreamProvider);
  container.invalidate(journalEntriesStreamProvider);
  container.invalidate(journalEntriesThroughPeriodEndProvider);
  container.invalidate(bankLinesStreamProvider);
  container.invalidate(accountingSettingsProvider);
  container.invalidate(accountingInventoryValueProvider);
}

/// Logs GL/POS counts after bootstrap — plain function, not a FutureProvider.
Future<void> logAccountingStartupDiagnostics(Ref ref) async {
  final backend = ref.read(accountingBackendLabelProvider);
  final dittoReady = ref.read(dittoReadyProvider);
  final businessId = ref.read(accountingBusinessIdProvider);
  final branchId = ref.read(accountingBranchIdProvider);
  final period = ref.read(accountingPeriodLabelProvider);

  final branch = ref.read(selectedBranchProvider);
  final txDitto = ref.read(accountingUseDittoForTransactionsProvider);
  final branchKeyKind = txDitto ? 'dittoUuid' : 'supabaseServerId';
  debugPrint(
    '[Accounting] ── startup ── $backend dittoReady=$dittoReady '
    'businessId=${businessId.isEmpty ? "(none)" : businessId} '
    'branchId=${branchId.isEmpty ? "(none)" : branchId} ($branchKeyKind'
    '${branch != null ? ', branch=${branch.name}' : ''}) period=$period',
  );

  if (businessId.isEmpty) {
    debugPrint('[Accounting] waiting for business selection — no seed yet');
    return;
  }

  // One-shot DQL only — do not subscribe to StreamProviders here; bootstrap
  // invalidations during startup can dispose Ditto FFI observers on macOS.
  try {
    if (ref.read(accountingBackendStrategyProvider) ==
            AccountingBackendStrategy.ditto &&
        ref.read(dittoReadyProvider)) {
      final ditto = ref.read(dittoServiceProvider);
      final coaRows = await ditto.queryCollection(
        'chart_of_accounts',
        'SELECT * FROM chart_of_accounts WHERE businessId = :businessId',
        {'businessId': businessId},
      );
      debugPrint(
        '[Accounting] chart_of_accounts (DQL): ${coaRows.length} rows',
      );
      if (coaRows.isNotEmpty) {
        final codes = coaRows
            .take(5)
            .map((r) => r['code'] ?? r['accountCode'] ?? '?')
            .join(', ');
        debugPrint('[Accounting]   sample codes: $codes');
      }

      // dart format off
      final journalRows = await ditto.queryCollection(
        'journal_entries',
        'SELECT status FROM journal_entries '
        'WHERE businessId = :businessId OR business_id = :businessId',
        {'businessId': businessId},
      );
      final pending =
          journalRows.where((r) => r['status'] == 'pending').length;
      final posted =
          journalRows.where((r) => r['status'] == 'posted').length;
      debugPrint(
        '[Accounting] journal_entries: ${journalRows.length} total '
        '($posted posted, $pending pending)',
      );

      final branchId = ref.read(accountingBranchIdProvider);
      if (branchId.isNotEmpty) {
        final txRows = await ditto.queryCollection(
          'transactions',
          'SELECT _id FROM transactions '
          'WHERE branchId = :branchId OR branch_id = :branchId',
          {'branchId': branchId},
        );
        debugPrint(
          '[Accounting] transactions (branch): ${txRows.length} rows',
        );
      // dart format on
      }
    }
  } catch (e) {
    debugPrint('[Accounting] startup DQL diagnostics error: $e');
  }

  debugPrint('[Accounting] ── startup complete ──');
}

/// Debug label for startup logs ([logAccountingStartupDiagnostics]).
final accountingBackendLabelProvider = Provider<String>((ref) {
  final strategy = ref.read(accountingBackendStrategyProvider);
  final txDitto = ref.read(accountingUseDittoForTransactionsProvider);
  final glDitto = ref.read(accountingUseDittoForLedgerProvider);
  return 'strategy=${strategy.name} tx=${txDitto ? "ditto" : "supabase"} '
      'ledger=${glDitto ? "ditto" : "supabase"}';
});
