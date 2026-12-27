import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';

void main() {
  testWidgets('filing the VAT return', (tester) async {
    await pumpBooks(
      tester,
      const AccountingTaxVatView(),
      overrides: [
        accountingVatProvider.overrideWithValue(
          const VatInfo(
            rate: 0.18,
            outputVat: 180,
            inputVat: 90,
            dueDate: '15 Nov 2026',
            totalSalesVatInclusive: 1180,
          ),
        ),
      ],
    );
    await tapAndSettle(tester, find.text(booksEn.booksFileWithRra));
    expectMessage(tester, booksEn.booksVatReturnSubmitted);
  });

  testWidgets('printing and exporting the financial statements', (
    tester,
  ) async {
    await pumpBooks(
      tester,
      const AccountingFinancialStatementsView(),
      overrides: [
        accountingJournalProvider.overrideWithValue(const []),
        accountingLiquidBalancesProvider.overrideWithValue(const []),
      ],
    );
    await tapAndSettle(tester, find.text(booksEn.booksPrint));
    expectMessage(
      tester,
      booksEn.booksPreparingPrintLayout,
      detail: 'Oct 2026',
      icon: Icons.print_outlined,
    );
    await tapAndSettle(tester, find.text('PDF'));
    expectMessage(tester, booksEn.booksGeneratingPdf, detail: 'RWF');
  });
}
