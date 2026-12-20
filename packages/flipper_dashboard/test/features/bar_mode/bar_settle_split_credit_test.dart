// flutter test test/features/bar_mode/bar_settle_split_credit_test.dart --dart-define=FLUTTER_TEST_ENV=true
//
// A table paid partly now and partly on credit: the split rows offer Credit,
// the screen asks who owes it, and the tab becomes a loan that opens owing
// only the credit row, with a payment row for each part.

import 'package:flipper_dashboard/features/bar_mode/bar_credit.dart';
import 'package:flipper_dashboard/features/bar_mode/providers/bar_mode_providers.dart';
import 'package:flipper_dashboard/features/bar_mode/screens/bar_settle_desktop.dart';
import 'package:flipper_dashboard/features/bar_mode/screens/bar_settle_mobile.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_credit_tile.dart';
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/models/bar_table.dart';
import 'package:flipper_services/payment_methods.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/customer.model.dart';
import 'package:supabase_models/brick/models/tenant.model.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';
import 'bar_real_fonts.dart';

const _desk = Size(1440, 912);
const _phone = Size(390, 844);

class _MockSettings extends Mock implements SettingsService {}

class _Services extends BarServices {
  const _Services(this.box, this.sync);

  @override
  final LocalStorage box;

  @override
  final DatabaseSyncInterface sync;
}

class _Bar extends BarModeNotifier {
  _Bar(this._initial);

  final BarModeState _initial;

  @override
  BarModeState build() => _initial;
}

final _table = BarTable(
  id: 'tb4',
  branchId: 'b1',
  zoneId: 'z1',
  zoneName: 'Main Bar',
  name: 'B4',
  seats: 4,
);

ITransaction _tx({String? receiptType, int? receiptNumber}) => ITransaction(
  id: 'tab-1',
  branchId: 'b1',
  status: 'parked',
  transactionType: 'Sale',
  paymentType: 'CASH',
  subTotal: 7000,
  cashReceived: 0,
  customerChangeDue: 0,
  isIncome: true,
  isExpense: false,
  agentId: 't1',
  ticketName: 'B4',
  receiptType: receiptType,
  receiptNumber: receiptNumber,
  updatedAt: DateTime.now().toUtc(),
);

final _lines = [
  TransactionItem(
    name: 'FP0076',
    qty: 2,
    price: 3500,
    discount: 0,
    prc: 3500,
    ttCatCd: 'B',
    loggedByTenantId: 't1',
  ),
];

final _terms = BarCreditTerms(
  customer: Customer(
    id: 'c1',
    custNm: 'Aline',
    telNo: '0788123456',
    branchId: 'b1',
  ),
  dueDate: DateTime.utc(2027, 1, 9),
);

late MockDatabaseSync _sync;
late MockBox _box;

Future<_Bar> _pump(WidgetTester tester, Widget screen, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final bar = _Bar(
    BarModeState(
      screen: BarScreen.settle,
      activeCashier: Tenant(id: 't1', name: 'Richard Mugisha'),
      activeTable: _table,
      activeTab: _tx(),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        barModeProvider.overrideWith(() => bar),
        barTabLinesProvider(
          'tab-1',
        ).overrideWith((ref) => Stream.value(_lines)),
        barStaffProvider.overrideWith(
          (ref) async => [Tenant(id: 't1', name: 'Richard Mugisha')],
        ),
        hotelRoomChargeAvailableProvider.overrideWithValue(false),
        barServicesProvider.overrideWithValue(_Services(_box, _sync)),
        barCreditTermsPickerProvider.overrideWithValue(
          (context, {required mobile, current}) async => _terms,
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: screen),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return bar;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Opens the split, turns the MoMo row into Credit and pays 3,000 cash.
Future<void> _cashThenCredit(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('barSplitPayment')));
  await _settle(tester);
  await tester.tap(find.text('Mobile Money').last);
  await _settle(tester);
  await tester.tap(find.text('Credit').last);
  await _settle(tester);
  await tester.enterText(find.byType(TextField).first, '3000');
  await _settle(tester);
}

void main() {
  setUpAll(() async {
    registerFallbackValue(Strategy.capella);
    registerFallbackValue(_tx());
    registerFallbackValue(DateTime.utc(2027));
    registerFallbackValue(<TransactionItem>[]);
    await loadBarRealFonts();
  });

  setUp(() async {
    await getIt.reset();
    _box = MockBox();
    when(() => _box.getBranchId()).thenReturn('b1');
    when(() => _box.getBusinessId()).thenReturn('biz1');
    when(() => _box.getUserId()).thenReturn('u1');
    when(() => _box.currentSaleCustomerPhoneNumber()).thenReturn('783054874');
    when(() => _box.readString(key: any(named: 'key'))).thenReturn(null);
    when(() => _box.readBool(key: any(named: 'key'))).thenReturn(false);
    when(() => _box.isProformaMode()).thenReturn(false);
    when(() => _box.isTrainingMode()).thenReturn(false);
    when(
      () => _box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    getIt.registerSingleton<LocalStorage>(_box);
    getIt.registerSingleton<SyncStrategy>(
      MockSyncStrategy(),
      instanceName: 'strategy',
    );
    final settings = _MockSettings();
    when(
      () => settings.isAllowSellingBelowStock(),
    ).thenAnswer((_) async => true);
    getIt.registerSingleton<SettingsService>(settings);

    _sync = MockDatabaseSync();
    when(
      () => _sync.barTabLines(transactionId: any(named: 'transactionId')),
    ).thenAnswer((_) async => _lines);
    // Already receipted: the test files nothing with RRA.
    when(
      () => _sync.getTransaction(id: any(named: 'id')),
    ).thenAnswer((_) async => _tx(receiptType: 'NS', receiptNumber: 41));
    when(
      () => _sync.parkBarTabAsLoan(
        transaction: any(named: 'transaction'),
        lines: any(named: 'lines'),
        customerId: any(named: 'customerId'),
        customerName: any(named: 'customerName'),
        customerPhone: any(named: 'customerPhone'),
        dueDate: any(named: 'dueDate'),
        note: any(named: 'note'),
        alreadyPaid: any(named: 'alreadyPaid'),
      ),
    ).thenAnswer((i) async => i.namedArguments[#transaction] as ITransaction);
    when(
      () => _sync.savePaymentType(
        transactionId: any(named: 'transactionId'),
        amount: any(named: 'amount'),
        paymentMethod: any(named: 'paymentMethod'),
        payerName: any(named: 'payerName'),
        singlePaymentOnly: any(named: 'singlePaymentOnly'),
        saleCompletionFastPath: any(named: 'saleCompletionFastPath'),
      ),
    ).thenAnswer((_) async {});
  });

  tearDown(() async => getIt.reset());

  void expectLoanOwing4000({required _Bar bar, String paid = 'Cash'}) {
    final park = verify(
      () => _sync.parkBarTabAsLoan(
        transaction: captureAny(named: 'transaction'),
        lines: any(named: 'lines'),
        customerId: 'c1',
        customerName: 'Aline',
        customerPhone: '0788123456',
        dueDate: any(named: 'dueDate'),
        note: any(named: 'note'),
        alreadyPaid: 3000,
      ),
    )..called(1);
    final booked = park.captured.single as ITransaction;
    // Filed with RRA under the first tender with money, as a POS split is.
    expect(booked.paymentType, paid);
    expect(booked.cashReceived, 3000);

    verifyInOrder([
      for (final (amount, method, clear) in [
        (3000.0, paid, true),
        (4000.0, 'CREDIT', false),
      ])
        () => _sync.savePaymentType(
          transactionId: 'tab-1',
          amount: amount,
          paymentMethod: method,
          payerName: any(named: 'payerName'),
          singlePaymentOnly: clear,
          saleCompletionFastPath: true,
        ),
    ]);
    expect(bar.state.screen, BarScreen.tables);
    expect(bar.state.toastMessage, 'B4 → Aline · RWF 4,000 on credit');
  }

  testWidgets('desk: part cash, the rest on credit', (tester) async {
    final bar = await _pump(tester, const BarSettleDesktopScreen(), _desk);
    final l10n = FlipperAppLocalizations.of(
      tester.element(find.byType(BarSettleDesktopScreen)),
    );
    // Before any credit the receipt phone is asked for, as for any sale.
    expect(find.text(l10n.barReceiptPhoneNumber.toUpperCase()), findsOneWidget);

    await _cashThenCredit(tester);

    final confirm = find.text('Take RWF 3,000 · RWF 4,000 on credit');
    expect(confirm, findsOneWidget);
    // The debtor's phone goes on the receipt instead.
    expect(find.text(l10n.barReceiptPhoneNumber.toUpperCase()), findsNothing);
    expect(find.text(l10n.barCreditPickCustomerFirst), findsOneWidget);

    // Nobody owes it yet, so nothing happens.
    await tester.tap(confirm);
    await _settle(tester);
    verifyNever(
      () => _sync.parkBarTabAsLoan(
        transaction: any(named: 'transaction'),
        lines: any(named: 'lines'),
        customerId: any(named: 'customerId'),
        customerName: any(named: 'customerName'),
        customerPhone: any(named: 'customerPhone'),
        dueDate: any(named: 'dueDate'),
        note: any(named: 'note'),
        alreadyPaid: any(named: 'alreadyPaid'),
      ),
    );

    await tester.tap(find.byType(BarCreditTile));
    await _settle(tester);
    expect(find.textContaining('Aline owes RWF 4,000'), findsOneWidget);

    await tester.tap(confirm);
    await _settle(tester);
    expectLoanOwing4000(bar: bar);
  });

  testWidgets('phone: part cash, the rest on credit', (tester) async {
    final bar = await _pump(tester, const BarSettleMobileScreen(), _phone);

    await _cashThenCredit(tester);
    await tester.ensureVisible(find.byType(BarCreditTile));
    await tester.tap(find.byType(BarCreditTile));
    await _settle(tester);

    final confirm = find.text('Put RWF 4,000 on credit');
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    await _settle(tester);
    expectLoanOwing4000(bar: bar);
  });

  for (final (name, screen, size) in [
    ('desk', const BarSettleDesktopScreen() as Widget, _desk),
    ('phone', const BarSettleMobileScreen() as Widget, _phone),
  ]) {
    testWidgets('$name: part MoMo, the rest on credit', (tester) async {
      final bar = await _pump(tester, screen, size);

      // Credit on the second row, then the first row from Cash to MoMo.
      await tester.ensureVisible(find.byKey(const Key('barSplitPayment')));
      await tester.tap(find.byKey(const Key('barSplitPayment')));
      await _settle(tester);
      await tester.tap(find.text('Mobile Money').last);
      await _settle(tester);
      await tester.tap(find.text('Credit').last);
      await _settle(tester);
      await tester.tap(find.text('Cash').last);
      await _settle(tester);
      await tester.tap(find.text('Mobile Money').last);
      await _settle(tester);
      await tester.enterText(find.byType(TextField).first, '3000');
      await _settle(tester);

      await tester.ensureVisible(find.byType(BarCreditTile));
      await tester.tap(find.byType(BarCreditTile));
      await _settle(tester);
      final confirm = find.textContaining('RWF 4,000 on credit');
      await tester.ensureVisible(confirm.last);
      await tester.tap(confirm.last);
      await _settle(tester);
      // The loan is filed under MoMo, the first tender with money.
      expectLoanOwing4000(bar: bar, paid: kMobileMoney);
    });

    testWidgets('$name: a split started from Credit folds back to it', (
      tester,
    ) async {
      await _pump(tester, screen, size);
      await tester.ensureVisible(find.byType(BarCreditTile));
      await tester.tap(find.byType(BarCreditTile));
      await _settle(tester);
      expect(find.text('Put RWF 7,000 on credit'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('barSplitPayment')));
      await tester.tap(find.byKey(const Key('barSplitPayment')));
      await _settle(tester);
      // Credit keeps its row; cash takes the bill until a figure is typed.
      expect(find.text('Credit'), findsWidgets);
      expect(find.text('7000'), findsOneWidget);

      // Dropping the cash row leaves the whole bill on credit again.
      await tester.tap(find.byIcon(Icons.close).last);
      await _settle(tester);
      expect(find.text('Put RWF 7,000 on credit'), findsOneWidget);
    });
  }
}
