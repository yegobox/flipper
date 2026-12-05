import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';

enum AccountingSearchKind {
  journal,
  account,
  invoice,
  bill,
  customer,
  supplier,
}

class AccountingSearchResult {
  const AccountingSearchResult({
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.key,
    this.uuid,
  });

  final AccountingSearchKind kind;
  final String title;
  final String subtitle;

  /// Journal entry id, account code or document id, depending on [kind].
  final String key;

  /// Backend id when known. Document and entry numbers are not unique (two
  /// suppliers can both have a BILL-2), so landing on a row matches on
  /// `uuid ?? key`.
  final String? uuid;

  /// What a view matches its rows against.
  String get rowKey => uuid ?? key;
}

/// Shortest query that is searched. One character matches almost everything.
const int accountingSearchMinChars = 2;

/// Most rows returned per kind.
const int accountingSearchPerKind = 6;

bool _hit(String hay, String q) =>
    hay.isNotEmpty && hay.toLowerCase().contains(q);

/// Case-insensitive substring search over data Books already holds in memory.
///
/// Pure and bounded: one pass per list that stops at [perKind] matches, so a
/// query costs at most one scan of each list and never touches a database.
/// A [perKind] of zero (or less) returns nothing.
List<AccountingSearchResult> searchAccounting(
  String query, {
  required List<JournalEntry> journal,
  required List<Account> accounts,
  required List<AccountingDocument> invoices,
  required List<AccountingDocument> bills,
  List<AccountingContact> customers = const [],
  List<AccountingContact> suppliers = const [],
  int perKind = accountingSearchPerKind,
}) {
  final q = query.trim().toLowerCase();
  if (perKind <= 0 || q.length < accountingSearchMinChars) return const [];

  final l10n = FlipperL10n.current;
  final out = <AccountingSearchResult>[];

  var n = 0;
  for (final a in accounts) {
    if (_hit(a.code, q) || _hit(a.name, q) || _hit(a.sub, q)) {
      out.add(
        AccountingSearchResult(
          kind: AccountingSearchKind.account,
          title: '${a.code} · ${a.name}',
          subtitle: '${l10n.account} · ${a.sub}',
          key: a.code,
        ),
      );
      if (++n >= perKind) break;
    }
  }

  n = 0;
  for (final e in journal) {
    if (_hit(e.id, q) || _hit(e.memo, q) || _hit(e.ref, q) || _hit(e.src, q)) {
      out.add(
        AccountingSearchResult(
          kind: AccountingSearchKind.journal,
          title: e.memo.isEmpty ? e.id : e.memo,
          subtitle: '${l10n.booksSearchJournalEntry} · ${e.id} · ${e.date}',
          key: e.id,
          uuid: e.uuid,
        ),
      );
      if (++n >= perKind) break;
    }
  }

  void docs(
    List<AccountingDocument> list,
    AccountingSearchKind kind,
    String label,
  ) {
    var c = 0;
    for (final d in list) {
      if (_hit(d.id, q) || _hit(d.who, q)) {
        out.add(
          AccountingSearchResult(
            kind: kind,
            title: '${d.id} · ${d.who}',
            subtitle: '$label · ${d.date}',
            key: d.id,
            uuid: d.uuid,
          ),
        );
        if (++c >= perKind) break;
      }
    }
  }

  docs(invoices, AccountingSearchKind.invoice, l10n.invoice);
  docs(bills, AccountingSearchKind.bill, l10n.booksBill);

  void contacts(
    List<AccountingContact> list,
    AccountingSearchKind kind,
    String label,
  ) {
    var c = 0;
    for (final p in list) {
      if (_hit(p.name, q) ||
          _hit(p.contact, q) ||
          _hit(p.email, q) ||
          _hit(p.phone, q) ||
          _hit(p.tin, q)) {
        out.add(
          AccountingSearchResult(
            kind: kind,
            title: p.name,
            subtitle: p.phone.isNotEmpty
                ? '$label · ${p.phone}'
                : (p.email.isNotEmpty ? '$label · ${p.email}' : label),
            key: p.id,
            uuid: p.uuid,
          ),
        );
        if (++c >= perKind) break;
      }
    }
  }

  contacts(customers, AccountingSearchKind.customer, l10n.customer);
  contacts(suppliers, AccountingSearchKind.supplier, l10n.booksSupplier);

  return out;
}
