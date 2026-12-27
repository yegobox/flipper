import 'package:flipper_web/features/apps/app_downloads_fab.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_sidebar.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_topbar.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/views/desktop/admin_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/aging_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/contacts_views.dart';
import 'package:flipper_web/modules/accounting/views/desktop/dashboard_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/journal_view.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flipper_web/modules/accounting/widgets/create_account_modal.dart';
import 'package:flipper_web/modules/accounting/widgets/expense_entry_panel.dart';
import 'package:flipper_web/modules/accounting/widgets/journal_composer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AccountingDesktopShell extends ConsumerWidget {
  const AccountingDesktopShell({super.key, this.offerApps = kIsWeb});

  /// Shows the floating "Get the apps" button on the page.
  final bool offerApps;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AccountingView view = ref.watch(accountingViewProvider);
    final composerOpen = ref.watch(composerOpenProvider);

    void openComposer() {
      ref.read(composerOpenProvider.notifier).state = true;
    }

    void openExpensePanel() {
      ref.read(expenseUiProvider.notifier).state = true;
    }

    void closeComposer() {
      ref.read(composerOpenProvider.notifier).state = false;
    }

    final scaffold = Scaffold(
      backgroundColor: AccountingTokens.workspaceBg,
      body: Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AccountingSidebar(),
              Expanded(
                child: Column(
                  children: [
                    const AccountingTopbar(),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final contentWidth = constraints.maxWidth.clamp(
                            0.0,
                            AccountingTokens.contentMaxWidth,
                          );
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              // Under the panels, which keep Save and Pay in
                              // the corner this button floats in.
                              AppDownloadsFab(
                                enabled: offerApps,
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: SizedBox(
                                    width: contentWidth,
                                    height: constraints.maxHeight,
                                    child: _DesktopViewRouter(
                                      view: view,
                                      onNewEntry: openComposer,
                                      onRecordExpense: openExpensePanel,
                                    ),
                                  ),
                                ),
                              ),
                              const AccountingContactsDrawerHost(),
                              const AccountingBillingPanelHost(),
                              const AccountingRecurringPanelHost(),
                              const AccountingExpensePanelHost(),
                              const CreateAccountModalHost(),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (composerOpen) JournalComposer(onClose: closeComposer),
        ],
      ),
    );
    return Theme(
      data: Theme.of(
        context,
      ).copyWith(popupMenuTheme: AccountingTokens.popupMenuTheme),
      child: scaffold,
    );
  }
}

class _DesktopViewRouter extends StatelessWidget {
  const _DesktopViewRouter({
    required this.view,
    required this.onNewEntry,
    required this.onRecordExpense,
  });

  final AccountingView view;
  final VoidCallback onNewEntry;
  final VoidCallback onRecordExpense;

  @override
  Widget build(BuildContext context) {
    return switch (view) {
      AccountingView.dashboard => AccountingDashboardView(
        onNewEntry: onNewEntry,
        onRecordExpense: onRecordExpense,
      ),
      AccountingView.invoices => const AccountingInvoicesView(),
      AccountingView.customers => const AccountingCustomersView(),
      AccountingView.ar => AccountingAgingView(
        kind: 'ar',
        onNewEntry: onNewEntry,
      ),
      AccountingView.bills => const AccountingBillsView(),
      AccountingView.suppliers => const AccountingSuppliersView(),
      AccountingView.ap => AccountingAgingView(
        kind: 'ap',
        onNewEntry: onNewEntry,
      ),
      AccountingView.journal => AccountingJournalView(
        onNewEntry: onNewEntry,
        onRecordExpense: onRecordExpense,
      ),
      AccountingView.ledger => const AccountingGeneralLedgerView(),
      AccountingView.recurring => const AccountingRecurringView(),
      AccountingView.bankRec => const AccountingBankRecView(),
      AccountingView.statements => const AccountingFinancialStatementsView(),
      AccountingView.trial => const AccountingTrialBalanceView(),
      AccountingView.tax => const AccountingTaxVatView(),
      AccountingView.coa => const AccountingChartOfAccountsView(),
      AccountingView.periodClose => const AccountingPeriodCloseView(),
      AccountingView.audit => const AccountingAuditView(),
      AccountingView.roles => const AccountingRolesView(),
    };
  }
}
