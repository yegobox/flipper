import 'package:flipper_dashboard/features/tickets/widgets/tickets_list.dart';
import 'package:flipper_dashboard/utils/ticket_handover_finalize.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_models/providers/kitchen_orders_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/tickets_provider.dart';
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/language_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/product_service.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

// flutter test test/features/tickets/reviewed_ticket_tap_test.dart
//
// Tapping a paid and reviewed ticket opened it in the cart, where it had to be
// paid and reviewed a second time.

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Settings extends Mock implements SettingsService {}

class _Language extends Mock implements Language {}

class _KeyPad extends Mock implements KeyPadService {}

class _Products extends Mock implements ProductService {}

class _App extends Mock implements AppService {}

class _Dialogs extends Mock implements DialogService {}

ITransaction _ticket([String status = AWAITING_HANDOVER, int? invoice]) =>
    ITransaction(
      invoiceNumber: invoice,
      id: 'ticket-9',
      branchId: 'branch-1',
      status: status,
      transactionType: 'sale',
      paymentType: 'CASH',
      cashReceived: 5000,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 10, 12, 13, 24),
      createdAt: DateTime.utc(2026, 10, 12, 13, 24),
      isIncome: true,
      isExpense: false,
      agentId: 'agent-test',
      subTotal: 5000,
      customerName: 'Mura',
    );

class _Host extends ConsumerStatefulWidget {
  const _Host();
  @override
  ConsumerState<_Host> createState() => _HostState();
}

class _HostState extends ConsumerState<_Host> with TicketsListMixin {
  @override
  Widget build(BuildContext context) =>
      Scaffold(body: buildTicketSection(context));
}

void main() {
  late _Capella capella;
  late _Settings settings;
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    registerFallbackValue(_ticket());
  });

  setUp(() async {
    await getIt.reset();
    capella = _Capella();
    settings = _Settings();
    final box = MockBox();
    final strategies = MockSyncStrategy();
    when(() => strategies.getStrategy(Strategy.capella)).thenReturn(capella);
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
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
  });
  tearDown(getIt.reset);

  Future<void> tapTicket(
    WidgetTester tester, {
    required Size size,
    required bool mayHandOver,
    String status = AWAITING_HANDOVER,
    Finder? on,
    bool settles = true,
    Future<bool> Function(VoidCallback? onCompleted)? finalize,
    List<String>? recorded,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          visibleTicketsProvider.overrideWithValue(
            AsyncData([_ticket(status)]),
          ),
          ticketsPaymentSumsProvider.overrideWith(
            (ref) => Stream.value(const <String, double>{}),
          ),
          if (finalize != null || recorded != null)
            ticketHandoverProvider.overrideWithValue((
              finalize:
                  ({
                    required context,
                    required ticket,
                    required handoverByUserId,
                    onCompleted,
                    viewModel,
                    recordHandover,
                    signedByAnother,
                    stockRetryDelay = Duration.zero,
                  }) => finalize!(onCompleted),
              record:
                  ({
                    required transactionId,
                    required handoverByUserId,
                    store,
                  }) async => recorded!.add('$transactionId $handoverByUserId'),
            )),
          canCollectPosPaymentProvider.overrideWithValue(true),
          saleDeviceIdProvider.overrideWith((ref) async => 'till-1'),
          kitchenOrderStagesProvider.overrideWith(
            (ref) => Stream.value(const {}),
          ),
          featureAccessProvider(
            userId: 'agent-test',
            featureName: AppFeature.StockHandover,
          ).overrideWithValue(mayHandOver),
        ],
        child: const MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: _Host(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(on ?? find.textContaining('Mura').first);
    if (settles) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }
  }

  void neverInCart() => verifyNever(
    () => capella.resumeSaleTicketFast(
      ticket: any(named: 'ticket'),
      agentId: any(named: 'agentId'),
      deviceId: any(named: 'deviceId'),
      branchId: any(named: 'branchId'),
      takeOver: any(named: 'takeOver'),
    ),
  );

  final confirm = find.widgetWithText(FilledButton, l10n.confirm);

  for (final (name, size) in [
    ('desktop', const Size(1400, 900)),
    ('phone', const Size(400, 850)),
  ]) {
    testWidgets('$name: opens Record handover for staff who may', (t) async {
      await tapTicket(t, size: size, mayHandOver: true);
      expect(confirm, findsOneWidget);
      neverInCart();
    });

    testWidgets('$name: does nothing for others', (t) async {
      await tapTicket(t, size: size, mayHandOver: false);
      expect(find.byType(Dialog), findsNothing);
      neverInCart();
    });
  }

  Future<void> confirmHandover(WidgetTester tester) async {
    await tapTicket(tester, size: const Size(1400, 900), mayHandOver: true);
    await tester.tap(confirm);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  testWidgets('handed over by another till: says recorded', (tester) async {
    when(
      () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
    ).thenAnswer((_) async => _ticket(COMPLETE));
    await confirmHandover(tester);
    expect(find.text(l10n.ticketHandoverRecordedReceipt), findsOneWidget);
  });

  testWidgets('no longer reviewed: never says recorded', (tester) async {
    when(
      () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
    ).thenAnswer((_) async => _ticket(PENDING));
    await confirmHandover(tester);
    expect(find.text(l10n.ticketHandoverNotCompleted), findsOneWidget);
    expect(find.text(l10n.ticketHandoverRecordedReceipt), findsNothing);
  });

  testWidgets('a failure before signing says no receipt', (tester) async {
    when(
      () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
    ).thenThrow(StateError('no store'));
    await confirmHandover(tester);
    expect(find.text(l10n.ticketHandoverFinalizeFailed), findsOneWidget);
  });

  testWidgets('review off, and no store: never says recorded', (tester) async {
    when(() => settings.enableTicketReviewWorkflow).thenReturn(false);
    await confirmHandover(tester);
    expect(find.text(l10n.ticketHandoverNotCompleted), findsOneWidget);
  });

  const desktop = Size(1400, 900);

  testWidgets('completed but stock not taken: says so', (tester) async {
    await tapTicket(
      tester,
      size: desktop,
      mayHandOver: true,
      on: find.text(l10n.ticketRecordHandover),
      finalize: (_) async => false,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text(l10n.ticketHandoverStockNotTaken), findsOneWidget);
  });

  testWidgets('review off: records it and says so', (tester) async {
    when(() => settings.enableTicketReviewWorkflow).thenReturn(false);
    final recorded = <String>[];
    await tapTicket(
      tester,
      size: desktop,
      mayHandOver: true,
      recorded: recorded,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(recorded, ['ticket-9 agent-test']);
    expect(find.text(l10n.ticketHandoverRecorded), findsOneWidget);
  });

  testWidgets('signed before, and no store: never says recorded', (
    tester,
  ) async {
    when(
      () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
    ).thenAnswer((_) async => _ticket(AWAITING_HANDOVER, 7));
    when(
      () => capella.transactionItems(
        transactionId: 'ticket-9',
        branchId: 'branch-1',
        active: true,
      ),
    ).thenAnswer((_) async => []);
    await confirmHandover(tester);
    expect(find.text(l10n.ticketHandoverNotCompleted), findsOneWidget);
  });

  testWidgets('Complete on a reviewed ticket asks to record the handover', (
    tester,
  ) async {
    await tapTicket(
      tester,
      size: desktop,
      mayHandOver: false,
      on: find.text(l10n.ticketComplete),
      // Its button spins as long as the dialog is open.
      settles: false,
    );
    expect(confirm, findsOneWidget);
    neverInCart();
  });

  testWidgets('Complete that fails says why', (tester) async {
    when(
      () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
    ).thenThrow(Exception('no store'));
    await tapTicket(
      tester,
      size: desktop,
      mayHandOver: true,
      status: PENDING_REVIEW,
      on: find.text(l10n.ticketComplete),
    );
    expect(find.text('no store'), findsOneWidget);
  });

  group('the list is behind and the ticket is already completed', () {
    setUp(
      () => when(
        () => capella.getTransaction(id: 'ticket-9', branchId: 'branch-1'),
      ).thenAnswer((_) async => _ticket(COMPLETE)),
    );

    testWidgets('Collect never opens it', (tester) async {
      await tapTicket(
        tester,
        size: desktop,
        mayHandOver: true,
        status: PARKED,
        on: find.text(l10n.ticketCollect),
      );
      expect(find.text(l10n.ticketAlreadyPaid), findsOneWidget);
      neverInCart();
    });

    testWidgets('Complete never opens it', (tester) async {
      await tapTicket(
        tester,
        size: desktop,
        mayHandOver: true,
        status: PENDING_REVIEW,
        on: find.text(l10n.ticketComplete),
      );
      expect(find.text(l10n.ticketAlreadyPaid), findsOneWidget);
      neverInCart();
    });
  });
}
