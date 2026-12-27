import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/widgets/create_account_modal.dart';
import 'package:flipper_web/modules/accounting/widgets/journal_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

class _LedgerDown extends FakeAccountingLedgerRepository {
  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  }) async => throw StateError('ledger down');
}

void main() {
  group('A new account', () {
    Future<List<Account>> create(
      WidgetTester tester,
      String code, {
      FakeAccountingLedgerRepository? ledger,
    }) async {
      final created = <Account>[];
      await pumpBooks(
        tester,
        CreateAccountModal(
          onClose: () {},
          onCreated: created.add,
          suggestedCode: code,
        ),
        overrides: [
          accountingLedgerRepositoryProvider.overrideWithValue(
            ledger ?? FakeAccountingLedgerRepository(),
          ),
        ],
      );
      await tester.enterText(find.byType(TextField).last, 'Fuel for bikes');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      return created;
    }

    testWidgets('is created', (tester) async {
      final created = await create(tester, '6999');
      expect(created.single.code, '6999');
      expectMessage(
        tester,
        booksEn.booksAccountCreated,
        detail: '6999 · Fuel for bikes',
      );
    });

    testWidgets('with a code in use is refused', (tester) async {
      expect(await create(tester, '1020'), isEmpty);
      expectMessage(
        tester,
        booksEn.booksCodeInUse,
        tone: FlipperMessageTone.warning,
      );
    });

    testWidgets('another device already took the code', (tester) async {
      final created = await create(
        tester,
        '6999',
        ledger: FakeAccountingLedgerRepository(
          coa: [
            const Account(
              code: '6999',
              name: 'Taken',
              type: AccountType.expense,
              sub: '',
              normal: AccountNormal.debit,
              bal: 0,
            ),
          ],
        ),
      );
      expect(created, isEmpty);
      expectMessage(
        tester,
        booksEn.booksCouldNotCreateAccount,
        detail: '6999',
        tone: FlipperMessageTone.error,
      );
    });
  });

  group('A journal draft', () {
    Future<int> save(
      WidgetTester tester,
      FakeAccountingLedgerRepository ledger,
    ) async {
      var closed = 0;
      await pumpBooks(
        tester,
        // The screen takes the composer away when it asks to close.
        StatefulBuilder(
          builder: (context, setState) => closed > 0
              ? const SizedBox.shrink()
              : JournalComposer(onClose: () => setState(() => closed++)),
        ),
        overrides: [
          accountingLedgerRepositoryProvider.overrideWithValue(ledger),
        ],
      );
      await tapAndSettle(tester, find.text(booksEn.booksSaveDraft));
      return closed;
    }

    testWidgets('is saved and closes the composer', (tester) async {
      final ledger = FakeAccountingLedgerRepository();
      expect(await save(tester, ledger), 1);
      expect(ledger.entries.single.status, JournalStatus.draft);
      expectMessage(tester, booksEn.booksDraftSaved);
    });

    testWidgets('that cannot be saved keeps the composer open', (tester) async {
      expect(await save(tester, _LedgerDown()), 0);
      expectMessage(
        tester,
        booksEn.booksCouldNotSaveEntry,
        detail: 'ledger down',
        tone: FlipperMessageTone.error,
      );
    });
  });
}
