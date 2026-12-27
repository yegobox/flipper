import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/data/fiscal_period_models.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_periods_repository.dart';
import 'package:flipper_web/modules/accounting/data/repository/accounting_recurring_repository.dart';
import 'package:flipper_web/modules/accounting/views/desktop/admin_views.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_switch.dart';
import 'package:flipper_web/modules/accounting/widgets/v3_doc_panels.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

const _rent = RecurringSchedule(
  id: 'R-01',
  name: 'Office rent',
  freq: 'Monthly',
  day: '1st',
  next: '1 Nov 2026',
  amount: 300000,
  debitCode: '6100',
  creditCode: '1020',
  iconName: 'Home',
  active: true,
);

class _Schedules implements AccountingRecurringRepository {
  _Schedules(this.rows);

  final List<RecurringSchedule> rows;
  final saved = <RecurringSchedule>[];

  @override
  Stream<List<RecurringSchedule>> watchSchedules({
    required String businessId,
  }) => Stream.value(rows);

  @override
  Future<void> upsertSchedule({
    required String businessId,
    required RecurringSchedule schedule,
  }) async => saved.add(schedule);

  @override
  Future<void> deleteSchedule({
    required String businessId,
    required String scheduleId,
  }) async {}
}

class _LedgerDown extends FakeAccountingLedgerRepository {
  @override
  Future<bool> entryExists({
    required String businessId,
    required String entryId,
  }) async => throw StateError('ledger down');

  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  }) async => throw StateError('ledger down');
}

class _Periods implements AccountingPeriodsRepository {
  _Periods({this.fail = false});

  final bool fail;
  final saved = <FiscalPeriod>[];

  @override
  Stream<List<FiscalPeriod>> watchPeriods({required String businessId}) =>
      Stream.value(const []);

  @override
  Future<void> upsertPeriod({
    required String businessId,
    required FiscalPeriod period,
  }) async {
    if (fail) throw StateError('no sync');
    saved.add(period);
  }
}

void main() {
  group('Recurring entries', () {
    Future<_Schedules> pump(
      WidgetTester tester, {
      RecurringSchedule schedule = _rent,
      FakeAccountingLedgerRepository? ledger,
    }) async {
      final schedules = _Schedules([schedule]);
      await pumpBooks(
        tester,
        const AccountingRecurringView(),
        overrides: [
          accountingRecurringRepositoryProvider.overrideWithValue(schedules),
          accountingLedgerRepositoryProvider.overrideWithValue(
            ledger ?? FakeAccountingLedgerRepository(),
          ),
        ],
      );
      return schedules;
    }

    testWidgets('pausing a schedule says so', (tester) async {
      final schedules = await pump(tester);
      await tapAndSettle(tester, find.byType(AccountingSwitch));
      expect(schedules.saved.single.active, isFalse);
      expectMessage(
        tester,
        booksEn.booksSchedulePaused,
        detail: 'Office rent',
        tone: FlipperMessageTone.info,
      );
    });

    testWidgets('resuming a schedule says so', (tester) async {
      final schedules = await pump(
        tester,
        schedule: _rent.copyWith(active: false),
      );
      await tapAndSettle(tester, find.byType(AccountingSwitch));
      expect(schedules.saved.single.active, isTrue);
      expectMessage(tester, booksEn.booksScheduleResumed);
    });

    testWidgets('run now posts once, then says it is already posted', (
      tester,
    ) async {
      final ledger = FakeAccountingLedgerRepository();
      await pump(tester, ledger: ledger);
      final runNow = find.text(booksEn.booksRunNow);

      await tapAndSettle(tester, runNow);
      expect(ledger.entries, hasLength(1));
      expectMessage(tester, booksEn.booksEntryPosted, detail: 'Office rent');

      await tapAndSettle(tester, runNow);
      expect(ledger.entries, hasLength(1));
      expectMessage(
        tester,
        booksEn.booksAlreadyPostedThisPeriod,
        tone: FlipperMessageTone.info,
      );
    });

    testWidgets('a failed run shows the error and saves nothing', (
      tester,
    ) async {
      final schedules = await pump(tester, ledger: _LedgerDown());
      await tapAndSettle(tester, find.text(booksEn.booksRunNow));
      expect(schedules.saved, isEmpty);
      expectMessage(
        tester,
        booksEn.booksCouldNotPostEntry,
        detail: 'ledger down',
        tone: FlipperMessageTone.error,
      );
    });

    for (final (ui, title) in [
      (const RecurringUiState(editingNew: true), booksEn.booksScheduleCreated),
      (const RecurringUiState(editing: _rent), booksEn.booksScheduleUpdated),
    ]) {
      testWidgets('saving in the editor: $title', (tester) async {
        final schedules = _Schedules(const [_rent]);
        await pumpBooks(
          tester,
          const AccountingRecurringPanelHost(),
          overrides: [
            accountingRecurringRepositoryProvider.overrideWithValue(schedules),
            recurringUiProvider.overrideWith((ref) => ui),
          ],
        );
        tester
            .widget<RecurringEditorPanel>(find.byType(RecurringEditorPanel))
            .onSaved(_rent);
        await tester.pumpAndSettle();
        expect(schedules.saved, [_rent]);
        expect(find.byType(RecurringEditorPanel), findsNothing);
        expectMessage(tester, title, detail: 'Office rent');
      });
    }
  });

  group('Period close', () {
    Future<_Periods> pump(
      WidgetTester tester, {
      required bool locked,
      bool fail = false,
      DateTime? month,
    }) async {
      final periods = _Periods(fail: fail);
      await pumpBooks(
        tester,
        const AccountingPeriodCloseView(),
        overrides: <Override>[
          accountingPeriodsRepositoryProvider.overrideWithValue(periods),
          if (month == null)
            periodCloseLockedProvider.overrideWithValue(locked),
          accountingDateRangeProvider.overrideWith((ref) {
            final day = month ?? DateTime(2026, 10);
            return (day, DateTime(day.year, day.month + 1, 0));
          }),
          periodCloseTasksProvider.overrideWithValue(const []),
        ],
      );
      return periods;
    }

    testWidgets('closing the month', (tester) async {
      final periods = await pump(tester, locked: false);
      await tapAndSettle(tester, find.text(booksEn.booksClosePeriod));
      expect(periods.saved.single.isClosed, isTrue);
      expectMessage(tester, booksEn.booksPeriodClosed, detail: 'Oct 2026');
    });

    testWidgets('a month that is not over cannot be closed yet', (
      tester,
    ) async {
      final now = DateTime.now();
      final periods = await pump(
        tester,
        locked: false,
        month: DateTime(now.year, now.month),
      );
      await tapAndSettle(tester, find.text(booksEn.booksClosePeriod));
      expect(periods.saved, isEmpty);
      expect(
        find.text(booksEn.booksCloseWhenMonthIsOver('Oct 2026')),
        findsOneWidget,
      );
      expect(find.text(booksEn.booksReopenPeriod), findsNothing);
    });

    testWidgets('a close that is not stored never claims to be', (
      tester,
    ) async {
      await pump(tester, locked: false, fail: true);
      await tapAndSettle(tester, find.text(booksEn.booksClosePeriod));
      expectMessage(
        tester,
        booksEn.booksCouldNotClosePeriod,
        detail: 'no sync',
        tone: FlipperMessageTone.error,
      );
    });

    testWidgets('reopening the month', (tester) async {
      final periods = await pump(tester, locked: true);
      await tapAndSettle(tester, find.text(booksEn.booksReopenPeriod));
      expect(periods.saved.single.isClosed, isFalse);
      expectMessage(tester, booksEn.booksPeriodReopened, detail: 'Oct 2026');
    });

    testWidgets('a reopen that is not stored shows the error', (tester) async {
      await pump(tester, locked: true, fail: true);
      await tapAndSettle(tester, find.text(booksEn.booksReopenPeriod));
      expectMessage(
        tester,
        booksEn.booksCouldNotReopenPeriod,
        detail: 'no sync',
        tone: FlipperMessageTone.error,
      );
    });
  });
}
