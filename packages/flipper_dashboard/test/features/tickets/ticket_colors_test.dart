import 'dart:io';

import 'package:flipper_dashboard/features/tickets/providers/handover_staff_provider.dart';
import 'package:flipper_dashboard/features/tickets/screens/review_queue_screen.dart';
import 'package:flipper_dashboard/features/tickets/screens/tickets_screen.dart';
import 'package:flipper_dashboard/features/tickets/widgets/handover_staff_picker_panel.dart';
import 'package:flipper_dashboard/features/tickets/widgets/review_queue_banner.dart';
import 'package:flipper_dashboard/features/tickets/widgets/tickets_list.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/models/kitchen_order.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_models/providers/kitchen_orders_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/tickets_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/language_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/product_service.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_ui/dialogs/ResumeTicketDialog.dart';
import 'package:flipper_ui/dialogs/SharedTicketDialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

// flutter test test/features/tickets/ticket_colors_test.dart
//
// Review was purple, Record handover teal and each ticket type had a hue of
// its own, none of them in the design system. Everything here is PosTokens.

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Settings extends Mock implements SettingsService {}

class _Language extends Mock implements Language {}

class _KeyPad extends Mock implements KeyPadService {}

class _Products extends Mock implements ProductService {}

class _App extends Mock implements AppService {}

class _Dialogs extends Mock implements DialogService {}

class _Router extends Mock implements RouterService {}

ITransaction _ticket(
  String id,
  String name, {
  String status = PARKED,
  bool isLoan = false,
  int installments = 1,
  double cash = 0,
  String? note,
}) => ITransaction(
  id: id,
  reference: id,
  branchId: 'branch-1',
  status: status,
  transactionType: 'sale',
  paymentType: 'CASH',
  cashReceived: cash,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 10, 12, 13, 24),
  createdAt: DateTime.utc(2026, 10, 12, 13, 24),
  isIncome: true,
  isExpense: false,
  agentId: 'agent-test',
  subTotal: 5000,
  customerName: name,
  customerPhone: '0783054874',
  cashierName: 'Aline',
  note: note,
  isLoan: isLoan,
  totalInstallments: installments,
);

final _loan = _ticket('A1', 'Loan Customer', isLoan: true, installments: 3);
final _layaway = _ticket('A2', 'Layaway Customer', isLoan: true);
final _regular = _ticket('A3', 'Regular Customer');
final _reviewed = _ticket(
  'A4',
  'Reviewed Customer',
  status: AWAITING_HANDOVER,
  cash: 5000,
);
final _pending = _ticket(
  'A5',
  'Pending Customer',
  status: PENDING_REVIEW,
  cash: 5000,
  note: 'Deliver before noon',
);

TransactionItem _item(String name) => TransactionItem(
  name: name,
  qty: 2,
  price: 1250,
  discount: 0,
  prc: 1250,
  ttCatCd: 'D',
  transactionId: _pending.id,
  branchId: 'branch-1',
);

const _desktop = Size(1400, 900);
const _phone = Size(400, 850);

void main() {
  late _Capella capella;
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    final settings = _Settings();
    final box = MockBox();
    final strategies = MockSyncStrategy();
    when(() => strategies.getStrategy(Strategy.capella)).thenReturn(capella);
    when(() => strategies.current).thenReturn(capella);
    when(
      () => capella.getPaymentType(transactionId: any(named: 'transactionId')),
    ).thenAnswer(
      (_) async => [
        TransactionPaymentRecord(
          transactionId: _pending.id,
          amount: 5000,
          paymentMethod: 'Mobile Money',
          createdAt: DateTime.utc(2026, 10, 12),
        ),
      ],
    );
    when(
      () => capella.customers(branchId: any(named: 'branchId')),
    ).thenAnswer((_) async => []);
    when(() => settings.enableTicketReviewWorkflow).thenReturn(true);
    when(box.getUserId).thenReturn('agent-test');
    when(box.getBranchId).thenReturn('branch-1');
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SettingsService>(settings);
    getIt.registerSingleton<Language>(_Language());
    getIt.registerSingleton<KeyPadService>(_KeyPad());
    getIt.registerSingleton<ProductService>(_Products());
    getIt.registerSingleton<AppService>(_App());
    getIt.registerSingleton<DialogService>(_Dialogs());
    getIt.registerSingleton<RouterService>(_Router());
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
  });
  tearDown(getIt.reset);

  Future<void> pump(WidgetTester tester, Size size, Widget home) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          visibleTicketsProvider.overrideWithValue(
            AsyncData([_loan, _layaway, _regular, _reviewed]),
          ),
          reviewQueueStreamProvider.overrideWith(
            (ref) => Stream.value([_pending]),
          ),
          ticketsPaymentSumsProvider.overrideWith(
            (ref) => Stream.value({_loan.id: 2000.0, _reviewed.id: 5000.0}),
          ),
          transactionItemsStreamProvider(
            transactionId: _pending.id,
            branchId: 'branch-1',
          ).overrideWith(
            (ref) => Stream.value([_item('Blue Pen'), _item('Notebook')]),
          ),
          transactionTotalPaidProvider(
            _pending.id,
          ).overrideWith((ref) async => 5000),
          handoverStaffProvider.overrideWith(
            (ref) async => const [
              HandoverStaffMember(
                userId: 'u-1',
                displayName: 'Jean Stock',
                initials: 'JS',
                phoneNumber: '250783054874',
              ),
            ],
          ),
          canCollectPosPaymentProvider.overrideWithValue(true),
          saleDeviceIdProvider.overrideWith((ref) async => 'till-1'),
          kitchenOrderStagesProvider.overrideWith(
            (ref) => Stream.value(const {}),
          ),
          for (final feature in [
            AppFeature.StockHandover,
            AppFeature.TicketReview,
          ]) ...[
            featureAccessProvider(
              userId: 'agent-test',
              featureName: feature,
            ).overrideWithValue(true),
            featureViewAccessProvider(
              userId: 'agent-test',
              featureName: feature,
            ).overrideWithValue(true),
          ],
        ],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Color? buttonColor(WidgetTester tester, Finder label) {
    final button = tester.widget<ButtonStyleButton>(
      find
          .ancestor(
            of: label,
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          )
          .first,
    );
    return button.style?.backgroundColor?.resolve({});
  }

  Color? textColor(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text).first).style?.color;

  Color? avatarOf(WidgetTester tester, String name) => tester
      .widget<CircleAvatar>(
        find.descendant(
          of: find.ancestor(
            of: find.text(name),
            matching: find.byType(TicketCard),
          ),
          matching: find.byType(CircleAvatar),
        ),
      )
      .backgroundColor;

  for (final (name, size) in [('desktop', _desktop), ('phone', _phone)]) {
    final compact = size == _phone;

    testWidgets('$name: every action on a ticket is brand blue', (t) async {
      for (final (label, card) in [
        (
          l10n.ticketReviewDetails,
          TicketCard(
            ticket: _pending,
            isSelected: false,
            paidAmount: 5000,
            compact: compact,
            showMarkReviewed: true,
            markReviewedLabel: l10n.ticketReviewDetails,
            onMarkReviewed: () {},
            onTap: () {},
            onDelete: () {},
            onSelectionChanged: (_) {},
          ),
        ),
        (
          l10n.ticketRecordHandover,
          TicketCard(
            ticket: _reviewed,
            isSelected: false,
            paidAmount: 5000,
            compact: compact,
            showRecordHandover: true,
            onRecordHandover: () {},
            onTap: () {},
            onDelete: () {},
            onSelectionChanged: (_) {},
          ),
        ),
        (
          l10n.ticketCollect,
          TicketCard(
            ticket: _regular,
            isSelected: true,
            paidAmount: 0,
            compact: compact,
            showCollect: true,
            onCollect: () {},
            onTap: () {},
            onDelete: () {},
            onSelectionChanged: (_) {},
          ),
        ),
        (
          l10n.ticketComplete,
          TicketCard(
            ticket: _regular,
            isSelected: false,
            isWhatsAppPickerActive: true,
            paidAmount: 5000,
            compact: compact,
            showComplete: true,
            onComplete: () {},
            onTap: () {},
            onDelete: () {},
            onSelectionChanged: (_) {},
          ),
        ),
      ]) {
        await pump(t, size, Scaffold(body: ListView(children: [card])));
        expect(buttonColor(t, find.text(label)), PosTokens.blue, reason: label);
      }
    });

    testWidgets('$name: the kitchen pill uses tokens', (t) async {
      for (final (stage, color) in [
        (KitchenStage.incoming, PosTokens.warnInk),
        (KitchenStage.inProgress, PosTokens.blue),
        (KitchenStage.ready, PosTokens.gainInk),
      ]) {
        await pump(
          t,
          size,
          Scaffold(
            body: ListView(
              children: [
                TicketCard(
                  ticket: _regular,
                  isSelected: false,
                  paidAmount: 0,
                  compact: compact,
                  kitchenStage: stage,
                  onTap: () {},
                  onDelete: () {},
                  onSelectionChanged: (_) {},
                ),
              ],
            ),
          ),
        );
        final icon = t.widget<Icon>(find.byIcon(Icons.restaurant_rounded));
        expect(icon.color, color, reason: '$stage');
      }
    });

    testWidgets('$name: ticket types share one look', (t) async {
      await pump(t, size, const TicketsScreen(transaction: null));
      expect(t.takeException(), isNull);

      // Small text stays readable on white (WCAG AA).
      for (final text in [
        l10n.ticketSearchHint,
        l10n.ticketsPendingSubtitle,
        if (!compact) l10n.ticketTotal.toUpperCase(),
      ]) {
        final ink = textColor(t, text)!.computeLuminance();
        expect(1.05 / (ink + 0.05), greaterThan(4.5), reason: text);
      }

      await t.tap(find.byKey(const ValueKey('ticket_filter_loan')));
      await t.pumpAndSettle();
      expect(avatarOf(t, 'Loan Customer'), PosTokens.blue);
      await t.tap(find.byKey(const ValueKey('ticket_filter_layaway')));
      await t.pumpAndSettle();
      expect(avatarOf(t, 'Layaway Customer'), PosTokens.blue);
      await t.tap(find.byKey(const ValueKey('ticket_filter_regular')));
      await t.pumpAndSettle();
      expect(avatarOf(t, 'Regular Customer'), PosTokens.blue);
      expect(
        textColor(t, l10n.ticketsRegularSection.toUpperCase()),
        PosTokens.ink2,
      );
    });

    testWidgets('$name: the review queue and its details', (t) async {
      await pump(t, size, const ReviewQueueScreen());
      await t.tap(find.text(l10n.ticketReviewDetails));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      expect(
        buttonColor(t, find.text(l10n.ticketMarkAsReviewed)),
        PosTokens.blue,
      );
      expect(
        textColor(t, l10n.ticketStatusPendingReview.toUpperCase()),
        PosTokens.warnInk,
      );
      expect(find.text('Blue Pen'), findsOneWidget);
      expect(find.text('MOBILE MONEY'), findsOneWidget);
    });

    testWidgets('$name: Record handover asks in brand blue', (t) async {
      await pump(t, size, const TicketsScreen(transaction: null));
      await t.tap(find.byKey(const ValueKey('ticket_filter_regular')));
      await t.pumpAndSettle();
      final record = find.text(l10n.ticketRecordHandover);
      await t.scrollUntilVisible(
        record,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.ensureVisible(record);
      await t.pumpAndSettle();
      await t.tap(record);
      await t.pumpAndSettle();

      expect(find.text(l10n.ticketCompleteHandoverTitle), findsOneWidget);
      expect(buttonColor(t, find.text(l10n.confirm)), PosTokens.blue);
    });
  }

  testWidgets('the checkout banner is brand blue', (t) async {
    await pump(
      t,
      _phone,
      const Scaffold(body: Column(children: [ReviewQueueBanner()])),
    );
    await t.tap(find.text(l10n.ticketsWaitingToReview(1)));
    await t.pumpAndSettle();

    expect(textColor(t, l10n.ticketsWaitingToReview(1)), PosTokens.blue);
    expect(textColor(t, l10n.ticketOpenReviewQueue), PosTokens.blue);
  });

  testWidgets('the order form staff picker', (t) async {
    await pump(
      t,
      _phone,
      HandoverStaffPickerPanel(
        ticket: _reviewed,
        onClose: () {},
        onStaffSelected: (_) {},
      ),
    );
    expect(
      t.widget<CircleAvatar>(find.byType(CircleAvatar)).backgroundColor,
      PosTokens.blue,
    );
  });

  for (final (name, icon, open) in [
    (
      'resume',
      Icons.account_balance_wallet_outlined,
      (BuildContext c) => showResumeTicketDialog(
        context: c,
        ticket: _pending.copyWith(isLoan: true),
        onResume: (_) async {},
      ),
    ),
    (
      'park',
      Icons.account_balance_wallet_rounded,
      (BuildContext c) =>
          showSharedTicketDialog(context: c, transaction: _regular),
    ),
  ]) {
    testWidgets('the $name sheet has no loan purple', (t) async {
      await pump(
        t,
        _phone,
        Scaffold(
          body: Builder(
            builder: (c) =>
                TextButton(onPressed: () => open(c), child: const Text('open')),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      final loan = find.byIcon(icon);
      if (name == 'resume') {
        expect(t.widget<Icon>(loan).color, PosTokens.ink2);
      } else {
        final box = t.widget<Container>(
          find.ancestor(of: loan, matching: find.byType(Container)).first,
        );
        expect((box.decoration! as BoxDecoration).color, PosTokens.blue);
      }
    });
  }

  test('ticket screens take every color from PosTokens', () {
    // PdfColors is the paper palette; white and transparent are not hues.
    final raw = RegExp(
      r'\bColor(\(0x|\.from)|(?<!Pdf)\bColors\.(?!white\b|transparent\b)',
    );
    final hits = <String>[
      for (final file
          in Directory('lib/features/tickets')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart')))
        for (final (i, line) in file.readAsLinesSync().indexed)
          if (raw.hasMatch(line)) '${file.path}:${i + 1}: ${line.trim()}',
    ];
    expect(hits, isEmpty);
  });
}
