import 'package:flipper_accounting/accounting_models.dart';
import 'package:flipper_accounting/liquid_accounts.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_statement_service.dart';
import '../../../helpers/accounting_unit_test_overrides.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Bank lines per account; records which account the bank-rec screen asked for.
class _Ledger extends FakeAccountingLedgerRepository {
  _Ledger([this.linesByAccount = const {}]);

  final Map<String, List<BankLine>> linesByAccount;
  final codes = <String>[];

  @override
  Stream<List<BankLine>> watchBankLines({
    required String businessId,
    String bankAccountCode = '1020',
  }) {
    codes.add(bankAccountCode);
    return Stream.value(linesByAccount[bankAccountCode] ?? const []);
  }
}

BankLine _line({bool matched = false}) =>
    BankLine(date: 'Oct 14', desc: 'Fee', amt: -300, matched: matched);

void main() {
  test(
    'bank reconciliation reads the account picked: Bank, then MoMo',
    () async {
      final ledger = _Ledger();
      final container = ProviderContainer(
        overrides: [
          ...accountingUnitTestOverrides(),
          accountingLedgerRepositoryProvider.overrideWithValue(ledger),
          accountingBusinessIdProvider.overrideWithValue('biz'),
        ],
      );
      addTearDown(container.dispose);

      container.listen(bankLinesStreamProvider, (_, _) {});
      await container.read(bankLinesStreamProvider.future);
      expect(ledger.codes.last, '1020');

      // SMS Bridge MoMo / Airtel lines live on Mobile money (1030).
      container.read(bankRecAccountCodeProvider.notifier).state = '1030';
      await container.read(bankLinesStreamProvider.future);
      expect(ledger.codes.last, '1030');
    },
  );

  test('another business starts bank reconciliation afresh', () {
    final container = ProviderContainer(
      overrides: accountingUnitTestOverrides(),
    );
    addTearDown(container.dispose);
    void open(String id) => container
        .read(selectedBusinessProvider.notifier)
        .set(placeholderBusiness(id));
    List<Object?> state() => [
      container.read(bankRecAccountCodeProvider),
      container.read(bankRecLocalLinesProvider)?.length,
      container.read(bankStatementMetaProvider)?.bankName,
      container.read(bankRecFinishedProvider),
    ];

    open('biz-1');
    container.read(bankRecAccountCodeProvider.notifier).state = '1030';
    container.read(bankRecLocalLinesProvider.notifier).state = [_line()];
    container.read(bankStatementMetaProvider.notifier).state =
        const ParsedStatement(bankName: 'MTN MoMo');
    container.read(bankRecFinishedProvider.notifier).state = true;

    // The same one again, as when its details have loaded.
    open('biz-1');
    expect(state(), ['1030', 1, 'MTN MoMo', true]);

    open('biz-2');
    expect(state(), ['1020', null, null, false]);
  });

  test('closing the period waits for the lines of every account', () async {
    final container = ProviderContainer(
      overrides: [
        ...accountingUnitTestOverrides(),
        accountingLedgerRepositoryProvider.overrideWithValue(
          _Ledger({
            '1020': [_line(matched: true)],
            '1030': [_line(), _line(matched: true)],
            '1031': [_line(), _line()],
          }),
        ),
        accountingBusinessIdProvider.overrideWithValue('biz'),
        accountingAccountsProvider.overrideWithValue([
          ...defaultChartOfAccountsSeed,
          providerChartAccount(providerAccountFor('1031')!),
        ]),
        accountingJournalProvider.overrideWithValue(const []),
        accountingInvoicesProvider.overrideWithValue(const []),
        accountingBillsProvider.overrideWithValue(const []),
        accountingArAgingProvider.overrideWithValue(const []),
        accountingApAgingProvider.overrideWithValue(const []),
        accountingVatProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    container.listen(periodCloseTasksProvider, (_, _) {});
    await pumpEventQueue();

    final task = container
        .read(periodCloseTasksProvider)
        .singleWhere((t) => t.goView == 'bankrec');
    expect(task.detail, '3 statement lines unmatched');
    expect(task.done, isFalse);
  });
}
