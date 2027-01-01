import 'dart:async';

import 'package:flipper_accounting/audit_trail_recorder.dart';
import 'package:flipper_accounting/bill_payments.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/core/supabase_provider.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/modules/accounting/data/accounting_backend_config.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_math.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/bank_rec_matching.dart';
import 'package:flipper_web/modules/accounting/data/fiscal_period_models.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_periods_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_periods_repository.dart';
import 'package:flipper_web/modules/accounting/data/party_models.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_documents_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_recurring_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_documents_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_recurring_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_party_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/party_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_documents_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_accounting_recurring_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/supabase_party_repository.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:intl/intl.dart';

// ─── Documents repository ────────────────────────────────────────────────────

final accountingDocumentsRepositoryProvider =
    Provider<AccountingDocumentsRepository>((ref) {
      final strategy = ref.watch(accountingBackendStrategyProvider);
      if (strategy == AccountingBackendStrategy.ditto) {
        return DittoAccountingDocumentsRepository(
          ref.watch(dittoServiceProvider),
        );
      }
      return SupabaseAccountingDocumentsRepository(ref.watch(supabaseProvider));
    });

final accountingRecurringRepositoryProvider =
    Provider<AccountingRecurringRepository>((ref) {
      final strategy = ref.watch(accountingBackendStrategyProvider);
      if (strategy == AccountingBackendStrategy.ditto) {
        return DittoAccountingRecurringRepository(
          ref.watch(dittoServiceProvider),
        );
      }
      return SupabaseAccountingRecurringRepository(ref.watch(supabaseProvider));
    });

final invoicesStreamProvider = StreamProvider<List<AccountingDocument>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return const Stream.empty();
  return ref
      .watch(accountingDocumentsRepositoryProvider)
      .watchDocuments(businessId: businessId, kind: DocKind.invoice);
});

final billsStreamProvider = StreamProvider<List<AccountingDocument>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return const Stream.empty();
  return ref
      .watch(accountingDocumentsRepositoryProvider)
      .watchDocuments(businessId: businessId, kind: DocKind.bill);
});

/// Extension records only (terms / contact person / since-label) from
/// accounting_contacts. Identity now lives on the canonical party row —
/// see [customerPartiesStreamProvider].
final customersStreamProvider = StreamProvider<List<AccountingContact>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return const Stream.empty();
  return ref
      .watch(accountingDocumentsRepositoryProvider)
      .watchContacts(businessId: businessId, isCustomer: true);
});

final suppliersStreamProvider = StreamProvider<List<AccountingContact>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return const Stream.empty();
  return ref
      .watch(accountingDocumentsRepositoryProvider)
      .watchContacts(businessId: businessId, isCustomer: false);
});

// ─── Canonical party store (shared with POS) ─────────────────────────────────

/// Branch key for the canonical `customers`/`suppliers` stores.
///
/// Single chokepoint by design: BOTH backends key parties on the branch UUID
/// (`customers.branch_id` references branches(id); POS writes
/// `branchId = getBranchId()` which is the same uuid) — unlike transactions,
/// which use serverId on Supabase.
final partyBranchIdProvider = Provider<String>((ref) {
  return ref.watch(selectedBranchProvider)?.id ?? '';
});

final partyRepositoryProvider = Provider<PartyRepository>((ref) {
  final strategy = ref.watch(accountingBackendStrategyProvider);
  if (strategy == AccountingBackendStrategy.ditto) {
    return DittoPartyRepository(
      ref.watch(dittoServiceProvider),
      ref.watch(supabaseProvider),
    );
  }
  return SupabasePartyRepository(
    ref.watch(supabaseProvider),
    ref.watch(dittoServiceProvider),
  );
});

final customerPartiesStreamProvider = StreamProvider<List<Party>>((ref) {
  final branchId = ref.watch(partyBranchIdProvider);
  if (branchId.isEmpty) return const Stream.empty();
  return ref
      .watch(partyRepositoryProvider)
      .watchParties(branchId: branchId, kind: PartyKind.customer);
});

final supplierPartiesStreamProvider = StreamProvider<List<Party>>((ref) {
  final branchId = ref.watch(partyBranchIdProvider);
  if (branchId.isEmpty) return const Stream.empty();
  return ref
      .watch(partyRepositoryProvider)
      .watchParties(branchId: branchId, kind: PartyKind.supplier);
});

// ─── UI state ────────────────────────────────────────────────────────────────

final pendingDocEditorProvider = StateProvider<PendingDocEditor?>(
  (ref) => null,
);

/// Detail / new-contact panels render in [AccountingContactsDrawerHost] at shell edge.
final contactsUiProvider = StateProvider<ContactsUiState?>((ref) => null);

/// Invoice/bill panels render in [AccountingBillingPanelHost] at shell edge.
final billingUiProvider = StateProvider<BillingUiState?>((ref) => null);

/// Persisted recurring schedules from the `accounting_recurring_schedules`
/// collection — survives restarts and syncs across devices.
final recurringSchedulesStreamProvider =
    StreamProvider<List<RecurringSchedule>>((ref) {
      final businessId = ref.watch(accountingBusinessIdProvider);
      if (businessId.isEmpty) return const Stream.empty();
      return ref
          .watch(accountingRecurringRepositoryProvider)
          .watchSchedules(businessId: businessId);
    });

final recurringSchedulesProvider = Provider<List<RecurringSchedule>>((ref) {
  return ref.watch(recurringSchedulesStreamProvider).value ?? const [];
});

/// Recurring-schedule editor panel renders in [AccountingRecurringPanelHost].
final recurringUiProvider = StateProvider<RecurringUiState?>((ref) => null);

/// Session-local audit entries (immediate UI feedback). The durable record
/// lives in [persistedAuditLogProvider]; appendAuditLog writes both.
final auditLogProvider = StateProvider<List<AuditEntry>>((ref) => []);

/// Persisted audit trail from the Ditto `accounting_audit_logs` collection —
/// survives restarts, syncs across devices, and includes system events
/// (POS posting, auto-poster, backfill sweep, loan customer linking).
final persistedAuditLogProvider = StreamProvider<List<AuditEntry>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return const Stream.empty();
  return ref
      .watch(dittoServiceProvider)
      .watchCollection(
        'accounting_audit_logs',
        'SELECT * FROM accounting_audit_logs WHERE businessId = :businessId '
            'ORDER BY ts DESC LIMIT 300',
        {'businessId': businessId},
      )
      .map((rows) => rows.map(auditEntryFromRow).toList());
});

/// Maps a persisted `accounting_audit_logs` row to the UI [AuditEntry].
AuditEntry auditEntryFromRow(Map<String, dynamic> row) {
  final tsRaw = row['ts']?.toString() ?? '';
  final dt = DateTime.tryParse(tsRaw)?.toLocal();
  return AuditEntry(
    id: (row['id'] ?? row['_id'] ?? '').toString(),
    ts: dt != null ? DateFormat('d MMM y · HH:mm').format(dt) : tsRaw,
    user: (row['user'] ?? '—').toString(),
    role: (row['role'] ?? 'System').toString(),
    action: (row['action'] ?? '').toString(),
    target: (row['target'] ?? '').toString(),
    detail: (row['detail'] ?? '').toString(),
    iconName: (row['iconName'] ?? 'Receipt').toString(),
    tone: AuditTone.values.firstWhere(
      (t) => t.name == row['tone'],
      orElse: () => AuditTone.slate,
    ),
  );
}

final teamExtraProvider = StateProvider<List<TeamMember>>((ref) => []);

/// Periods are read and written through Ditto whatever `ACCOUNTING_BACKEND`
/// says: it is the authoritative accounting store, and where data-connector
/// and the tills read which months are closed. The Postgres `fiscal_periods`
/// table grants `authenticated` SELECT only, so a client cannot write there.
final accountingPeriodsRepositoryProvider =
    Provider<AccountingPeriodsRepository>((ref) {
      return DittoAccountingPeriodsRepository(ref.watch(dittoServiceProvider));
    });

/// Every fiscal period recorded for the business.
final fiscalPeriodsProvider = StreamProvider<List<FiscalPeriod>>((ref) {
  ref.watch(dittoReadyProvider);
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return Stream.value(const <FiscalPeriod>[]);
  return ref
      .watch(accountingPeriodsRepositoryProvider)
      .watchPeriods(businessId: businessId);
});

/// The period the close screen acts on: the month the selected range ends in.
///
/// A month nobody has closed has no row, which is not an error -- it is an open
/// period, so a missing row degrades to open rather than failing closed.
final currentFiscalPeriodProvider = Provider<FiscalPeriod>((ref) {
  final (_, end) = ref.watch(accountingDateRangeProvider);
  final label = ref.watch(accountingPeriodLabelProvider);
  final key = FiscalPeriod.keyFor(end);

  final periods = ref.watch(fiscalPeriodsProvider).asData?.value ?? const [];
  for (final p in periods) {
    if (p.key == key) return p;
  }
  return FiscalPeriod.openMonth(end, name: label);
});

/// Whether the current period is closed, as the ledger sees it: a month that
/// is not over yet still takes entries.
final periodCloseLockedProvider = Provider<bool>((ref) {
  return ref.watch(currentFiscalPeriodProvider).blocksPostingOn(DateTime.now());
});

/// Whether the current period is over, so that it can be closed.
final periodIsOverProvider = Provider<bool>((ref) {
  return ref.watch(currentFiscalPeriodProvider).isOverOn(DateTime.now());
});

/// Closes the current period, or reopens it.
///
/// Returns the period as written so the caller can report what happened;
/// throws if the write fails, so the UI never claims a close that did not
/// persist -- the failure mode the in-memory flag had by construction.
Future<FiscalPeriod> setCurrentPeriodClosed(
  WidgetRef ref, {
  required bool closed,
  required String actor,
  String? reopenReason,
}) async {
  final businessId = ref.read(accountingBusinessIdProvider);
  if (businessId.isEmpty) {
    throw StateError('No business selected; cannot change the period.');
  }
  final current = ref.read(currentFiscalPeriodProvider);
  final now = DateTime.now().toUtc();

  final next = closed
      ? current.copyWith(
          status: FiscalPeriodStatus.closed,
          closedAt: now,
          closedBy: actor,
        )
      : current.copyWith(
          status: FiscalPeriodStatus.open,
          reopenedAt: now,
          reopenedBy: actor,
          reopenReason: reopenReason,
        );

  await ref
      .read(accountingPeriodsRepositoryProvider)
      .upsertPeriod(businessId: businessId, period: next);
  return next;
}

final periodCloseTaskOverridesProvider = StateProvider<Map<String, bool>>(
  (ref) => {},
);

final docTabFilterProvider = StateProvider<DocTabFilter>(
  (ref) => DocTabFilter.all,
);

// ─── Derived contacts (canonical parties + extensions + aging) ───────────────

/// Canonical parties joined with their accounting extension records.
///
/// Identity (name/phone/email/tin) comes from the shared party row; the
/// accounting extras (contact person, terms, since-label) overlay from the
/// matching accounting_contacts extension (joined by partyId). Legacy
/// extension rows without a partyId are kept as standalone contacts.
List<AccountingContact> _joinPartiesWithExtensions({
  required List<Party> parties,
  required List<AccountingContact> extensions,
}) {
  final extByPartyId = <String, AccountingContact>{
    for (final e in extensions)
      if (e.partyId != null) e.partyId!: e,
  };

  return [
    for (final p in parties)
      AccountingContact(
        id: extByPartyId[p.id]?.id ?? p.id,
        partyId: p.id,
        uuid: extByPartyId[p.id]?.uuid,
        name: p.name,
        contact: extByPartyId[p.id]?.contact ?? '',
        phone: p.phone,
        email: p.email,
        tin: p.tin,
        since: extByPartyId[p.id]?.since ?? '—',
        terms: extByPartyId[p.id]?.terms ?? 'Net 30',
        balance: 0,
      ),
    // Legacy extension-only rows (no canonical party linked).
    ...extensions.where((e) => e.partyId == null),
  ];
}

List<AccountingContact> _mergeContacts({
  required List<AgingRow> aging,
  required List<AccountingContact> saved,
  required String idPrefix,
}) {
  final savedByPartyId = <String, AccountingContact>{
    for (final c in saved)
      if (c.partyId != null) c.partyId!: c,
  };
  final savedByName = <String, AccountingContact>{
    for (final c in saved) c.name: c,
  };

  String keyFor(AccountingContact c) => c.partyId ?? c.id;

  // Resolve every aging row to a contact key — by canonical party id when the
  // transaction carries one (names are free text and may differ per sale),
  // by name only as a walk-in fallback — and SUM balances per debtor.
  final balances = <String, int>{};
  final synthetic = <String, ({String? partyId, String name})>{};

  for (final row in aging) {
    AccountingContact? match;
    final pid = row.partyId;
    if (pid != null && pid.isNotEmpty) match = savedByPartyId[pid];
    match ??= savedByName[row.name];

    String key;
    if (match != null) {
      key = keyFor(match);
    } else if (pid != null && pid.isNotEmpty) {
      key = pid;
      synthetic[key] = (partyId: pid, name: row.name);
    } else if (row.name.isNotEmpty) {
      key = '$idPrefix-${row.name.hashCode.abs()}';
      synthetic[key] = (partyId: null, name: row.name);
    } else {
      continue;
    }
    balances[key] = (balances[key] ?? 0) + row.total;
  }

  final out = <String, AccountingContact>{
    for (final c in saved)
      keyFor(c): balances.containsKey(keyFor(c))
          ? c.copyWith(balance: balances[keyFor(c)]!)
          : c,
  };
  synthetic.forEach((key, info) {
    out[key] = AccountingContact(
      id: key,
      partyId: info.partyId,
      name: info.name,
      contact: info.name,
      phone: '',
      email: '',
      tin: '',
      since: '—',
      terms: 'Net 30',
      balance: balances[key] ?? 0,
      fromAging: true,
    );
  });

  return out.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

final accountingCustomersProvider = Provider<List<AccountingContact>>((ref) {
  return _mergeContacts(
    aging: ref.watch(accountingArAgingProvider),
    saved: _joinPartiesWithExtensions(
      parties: ref.watch(customerPartiesStreamProvider).value ?? [],
      extensions: ref.watch(customersStreamProvider).value ?? [],
    ),
    idPrefix: 'C',
  );
});

final accountingSuppliersProvider = Provider<List<AccountingContact>>((ref) {
  return _mergeContacts(
    aging: ref.watch(accountingApAgingProvider),
    saved: _joinPartiesWithExtensions(
      parties: ref.watch(supplierPartiesStreamProvider).value ?? [],
      extensions: ref.watch(suppliersStreamProvider).value ?? [],
    ),
    idPrefix: 'S',
  );
});

// ─── Documents with overdue refresh ───────────────────────────────────────────

DocStatus _effectiveStatus(AccountingDocument doc) {
  // Its stored status says nothing about payment (see isLegacyPurchaseBill).
  if (doc.isLegacyPurchaseBill) return doc.status;
  if (doc.status == DocStatus.sent) {
    if (doc.total != null && docBalance(doc) <= 0) return DocStatus.paid;
    try {
      final due = DateFormat('d MMM y').parseLoose(doc.due);
      if (DateTime.now().isAfter(due)) return DocStatus.overdue;
    } catch (_) {}
    if (doc.amountPaid > 0) return DocStatus.partiallyPaid;
  }
  return doc.status;
}

List<AccountingDocument> _withOverdue(List<AccountingDocument> docs) {
  return [for (final d in docs) d.copyWith(status: _effectiveStatus(d))];
}

final accountingInvoicesProvider = Provider<List<AccountingDocument>>((ref) {
  return _withOverdue(ref.watch(invoicesStreamProvider).value ?? []);
});

/// Supplier payments recorded against bills (Ditto backend only).
final billPaymentsStreamProvider = StreamProvider<List<BillPayment>>((ref) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty ||
      ref.watch(accountingBackendStrategyProvider) !=
          AccountingBackendStrategy.ditto ||
      !ref.watch(dittoReadyProvider)) {
    return const Stream.empty();
  }
  return BillPaymentPoster(
    ref.watch(dittoServiceProvider),
  ).watchPayments(businessId);
});

final accountingBillsProvider = Provider<List<AccountingDocument>>((ref) {
  final bills = ref.watch(billsStreamProvider).value ?? [];
  final payments = ref.watch(billPaymentsStreamProvider).value ?? const [];
  final paidByBill = <String, int>{};
  for (final p in payments) {
    paidByBill[p.billDocId] = (paidByBill[p.billDocId] ?? 0) + p.amount;
  }
  return _withOverdue([
    for (final b in bills)
      b.uuid == null ? b : withPaymentsApplied(b, paidByBill[b.uuid] ?? 0),
  ]);
});

// ─── Team (current user + invited) ───────────────────────────────────────────

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+'));
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
}

final accountingTeamProvider = Provider<List<TeamMember>>((ref) {
  final userName = ref.watch(accountingUserNameProvider);
  final role = ref.watch(accountingUserRoleProvider);
  final extra = ref.watch(teamExtraProvider);
  final members = <TeamMember>[];
  if (userName.isNotEmpty) {
    members.add(
      TeamMember(
        id: 'U-you',
        name: userName,
        initials: _initials(userName),
        color: AccountingTokens.accent,
        email: '',
        role: role.isNotEmpty ? role : FlipperL10n.current.booksRoleOwner,
        last: FlipperL10n.current.booksActiveNow,
        you: true,
      ),
    );
  }
  members.addAll(extra);
  return members;
});

// ─── Period close checklist (derived + overrides) ────────────────────────────

/// How many statement lines of one account are not matched yet.
final _unmatchedLinesProvider = StreamProvider.autoDispose.family<int, String>((
  ref,
  accountCode,
) {
  final businessId = ref.watch(accountingBusinessIdProvider);
  if (businessId.isEmpty) return Stream.value(0);
  return ref
      .watch(accountingLedgerRepositoryProvider)
      .watchBankLines(businessId: businessId, bankAccountCode: accountCode)
      .map((lines) => lines.where((l) => !l.matched).length);
});

final periodCloseTasksProvider = Provider.autoDispose<List<CloseTask>>((ref) {
  final pending = ref.watch(pendingCountProvider);
  // Every account, not only the one picked in bank reconciliation.
  final accounts = ref.watch(accountingAccountsProvider);
  var unmatched = 0;
  // The task stays open until the chart and the lines of each account are in:
  // not knowing is not the same as having nothing left to match.
  var allCounted = accounts.isNotEmpty;
  for (final code in reconcilableAccountCodes(accounts)) {
    final count = ref.watch(_unmatchedLinesProvider(code));
    if (count.hasValue && !count.hasError) {
      unmatched += count.requireValue;
    } else {
      allCounted = false;
    }
  }
  final ar = ref.watch(accountingArAgingProvider);
  final invoices = ref.watch(accountingInvoicesProvider);
  final overdueInv = invoices
      .where((d) => d.status == DocStatus.overdue)
      .length;
  final ap = ref.watch(accountingApAgingProvider);
  final bills = ref.watch(accountingBillsProvider);
  final vat = ref.watch(accountingVatProvider);
  final overrides = ref.watch(periodCloseTaskOverridesProvider);
  final currency = ref.watch(accountingCurrencyProvider);

  bool done(String id, bool derived) => overrides[id] ?? derived;
  final l10n = FlipperL10n.current;

  return [
    CloseTask(
      id: 'ct1',
      label: l10n.booksTaskAllPosted,
      detail: pending > 0
          ? l10n.booksTaskPendingApproval(pending)
          : l10n.booksTaskNoPending,
      done: done('ct1', pending == 0),
      goView: 'journal',
      iconName: 'Receipt',
    ),
    CloseTask(
      id: 'ct2',
      label: l10n.booksTaskBankReconciled,
      detail: unmatched > 0
          ? l10n.booksTaskLinesUnmatched(unmatched)
          : allCounted
          ? l10n.booksTaskAllLinesMatched
          : '…',
      done: done('ct2', allCounted && unmatched == 0),
      goView: 'bankrec',
      iconName: 'Refresh',
    ),
    CloseTask(
      id: 'ct3',
      label: l10n.booksTaskReceivablesReviewed,
      detail: ar.isEmpty
          ? l10n.booksTaskNoOpenReceivables
          : overdueInv > 0
          ? l10n.booksTaskAgingOverdue(overdueInv)
          : l10n.booksTaskAgingBalances(ar.length),
      done: done('ct3', ar.isNotEmpty || invoices.isNotEmpty),
      goView: 'ar',
      iconName: 'ArrowUpRight',
    ),
    CloseTask(
      id: 'ct4',
      label: l10n.booksTaskPayablesReviewed,
      detail: ap.isEmpty
          ? l10n.booksTaskNoOpenPayables
          : l10n.booksTaskAllBillsEntered,
      done: done('ct4', ap.isNotEmpty || bills.isNotEmpty),
      goView: 'ap',
      iconName: 'ArrowDown',
    ),
    CloseTask(
      id: 'ct5',
      label: l10n.booksTaskVatPrepared,
      detail: vat == null
          ? l10n.booksTaskNoVatActivity
          : l10n.booksTaskVatNetPayable(
              '$currency ${money(vat.netPayable)}',
              vat.dueDate,
            ),
      done: done('ct5', vat != null),
      goView: 'tax',
      iconName: 'ShieldCheck',
    ),
    CloseTask(
      id: 'ct6',
      label: l10n.booksTaskDepreciationPosted,
      detail: pending > 0
          ? l10n.booksTaskDepreciationMaybePending
          : l10n.booksTaskDepreciationUpToDate,
      done: done('ct6', pending == 0),
      goView: 'journal',
      iconName: 'Stack',
    ),
  ];
});

// ─── Audit helpers ───────────────────────────────────────────────────────────

void appendAuditLog(
  WidgetRef ref, {
  required String action,
  required String target,
  required String detail,
  String iconName = 'Check',
  AuditTone tone = AuditTone.green,
}) => prepareAuditLog(
  ref,
  action: action,
  target: target,
  detail: detail,
  iconName: iconName,
  tone: tone,
)();

/// [appendAuditLog] for later: the returned call records the entry even when
/// the page behind [ref] is gone.
VoidCallback prepareAuditLog(
  WidgetRef ref, {
  required String action,
  required String target,
  required String detail,
  String iconName = 'Check',
  AuditTone tone = AuditTone.green,
}) {
  final user = ref.read(accountingUserNameProvider);
  final role = ref.read(accountingUserRoleProvider);
  final log = ref.read(auditLogProvider.notifier);
  final businessId = ref.read(accountingBusinessIdProvider);
  final recorder = businessId.isEmpty
      ? null
      : AuditTrailRecorder(ref.read(dittoServiceProvider));

  return () {
    final now = DateTime.now();
    final entry = AuditEntry(
      id: 'audit_ui_${now.toUtc().microsecondsSinceEpoch}',
      ts: DateFormat('d MMM y · HH:mm').format(now),
      user: user.isNotEmpty ? user : '—',
      role: role.isNotEmpty ? role : 'User',
      action: action,
      target: target,
      detail: detail,
      iconName: iconName,
      tone: tone,
    );
    if (log.mounted) log.update((entries) => [entry, ...entries]);

    // Persist so the trail survives restarts and syncs across devices.
    if (recorder != null) {
      unawaited(
        recorder.record(
          businessId: businessId,
          id: entry.id,
          action: action,
          target: target,
          detail: detail,
          user: entry.user,
          role: entry.role,
          tone: tone.name,
          iconName: iconName,
          src: 'Books',
          at: now.toUtc(),
        ),
      );
    }
  };
}

AccountingView? closeTaskView(String goView) => AccountingViewX.fromKey(goView);
