import 'package:flipper_dashboard/cashbook.dart';
import 'package:flipper_dashboard/widgets/sms_review/sms_review_section.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/date_range_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'test_helpers/setup.dart';

class _Range extends DateRange {
  _Range(this.range);

  final DateRangeModel range;

  @override
  DateRangeModel build() => range;
}

/// The Cash Book's period is in the language of the app.
void main() {
  late TestEnvironment env;

  setUpAll(() async {
    env = TestEnvironment();
    await env.init();
  });

  tearDownAll(() => env.dispose());

  setUp(() {
    env.injectMocks();
    env.stubCommonMethods();
  });

  /// Opens the Cash Book on [range] (today when null) with one sale of today.
  Future<void> pump(
    WidgetTester tester,
    String language, [
    DateRangeModel? range,
  ]) async {
    // Wide, because every letter of the test font is a full square.
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dateRangeProvider.overrideWith(
            () => _Range(range ?? DateRangeModel()),
          ),
          cashbookRecentTransactionsProvider.overrideWith(
            (ref) => Stream.value([
              ITransaction(
                id: 'sale-1',
                agentId: 'agent-1',
                branchId: '1',
                status: COMPLETE,
                transactionType: 'Sale',
                paymentType: 'CASH',
                cashReceived: 1000,
                customerChangeDue: 0,
                subTotal: 1000,
                createdAt: now,
                updatedAt: now,
                isIncome: true,
                isExpense: false,
              ),
            ]),
          ),
          // No SMS Bridge paired: the review banner stays hidden.
          smsReviewBranchIdProvider.overrideWithValue(''),
        ],
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: const Cashbook(isBigScreen: false),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  for (final (language, period, nothing) in [
    ('en', 'Last 30 days', 'Nothing matches this filter (Last 30 days).'),
    (
      'fr',
      '30 derniers jours',
      'Rien ne correspond à ce filtre (30 derniers jours).',
    ),
    (
      'rw',
      'Iminsi 30 ishize',
      "Nta kintu gihuye n'aka kayunguruzo (Iminsi 30 ishize).",
    ),
    (
      'sw',
      'Siku 30 zilizopita',
      'Hakuna kinacholingana na kichujio hiki (Siku 30 zilizopita).',
    ),
  ]) {
    testWidgets('$language: the last 30 days', (tester) async {
      await pump(tester, language);
      expect(find.text(period), findsOneWidget);

      // The only entry is a cash sale.
      await tester.tap(find.widgetWithText(ChoiceChip, 'MoMo'));
      await tester.pump();
      expect(find.text(nothing), findsOneWidget);
    });
  }

  for (final (language, day, days) in [
    ('en', 'Mar 5, 2026', 'Jan 5 – Mar 20, 2026'),
    ('fr', '5 mars 2026', '5 janv. – 20 mars 2026'),
    // intl has no Kinyarwanda.
    ('rw', 'Mar 5, 2026', 'Jan 5 – Mar 20, 2026'),
    ('sw', '5 Mac 2026', '5 Jan – 20 Mac 2026'),
  ]) {
    testWidgets('$language: a day and a range picked in the calendar', (
      tester,
    ) async {
      await pump(
        tester,
        language,
        DateRangeModel(
          startDate: DateTime(2026, 3, 5),
          endDate: DateTime(2026, 3, 5),
        ),
      );
      expect(find.text(day), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await pump(
        tester,
        language,
        DateRangeModel(
          startDate: DateTime(2026, 1, 5),
          endDate: DateTime(2026, 3, 20),
        ),
      );
      expect(find.text(days), findsOneWidget);
    });
  }
}
