import 'package:flipper_accounting/liquid_accounts.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/chart_account_resolver.dart';

/// A period's VAT figures, as its posted journal entries have them.
typedef VatFigures = ({int outputVat, int inputVat, int salesVatInclusive});

/// Reads the VAT of a period from the ledger, which already leaves out receipt
/// copies, training receipts and proformas, posts a refund as the reverse of
/// its sale, and books no VAT for a business that is not registered.
///
/// An entry that moves a sales account is a sale (or its reversal): its VAT is
/// output VAT. VAT next to stock, equipment or an expense was paid to a
/// supplier: input VAT. VAT against money alone is a payment to (or a refund
/// from) RRA, which settles the tax and changes neither figure.
VatFigures vatFiguresFromJournal(
  Iterable<JournalEntry> journal,
  List<Account> chart,
) {
  final vatCode = ChartAccountResolver(chart).vatPayable ?? '2100';
  final types = {for (final a in chart) a.code: a.type};
  var outputVat = 0;
  var inputVat = 0;
  var netSales = 0;

  for (final entry in journal) {
    if (entry.status != JournalStatus.posted) continue;
    // Credits minus debits. A corrected entry can keep 0/0 lines, which say
    // nothing about what it is.
    var vat = 0;
    var sales = 0;
    var isSale = false;
    var isPurchase = false;
    for (final line in entry.lines) {
      final moved = line.cr - line.dr;
      if (moved == 0) continue;
      if (line.ac == vatCode) {
        vat += moved;
        continue;
      }
      switch (types[line.ac]) {
        case AccountType.income:
          sales += moved;
          isSale = true;
        case AccountType.expense:
          isPurchase = true;
        case AccountType.asset when !isLiquidAccount(line.ac):
          isPurchase = true;
        default:
          break;
      }
    }
    if (isSale) {
      netSales += sales;
      outputVat += vat;
    } else if (isPurchase) {
      inputVat -= vat;
    }
  }
  return (
    outputVat: outputVat,
    inputVat: inputVat,
    salesVatInclusive: netSales + outputVat,
  );
}
