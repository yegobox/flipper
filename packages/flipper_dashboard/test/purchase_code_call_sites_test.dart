import 'dart:async';

import 'package:flipper_dashboard/PurchaseCodeForm.dart';
import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/mixins/previewCart.dart';
import 'package:flipper_dashboard/payment_confirmation.dart';
import 'package:flipper_dashboard/payments.dart';
import 'package:flipper_dashboard/widgets/purchase_code_dialog.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/FirebaseCrashlyticService.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/digital_receipt_service.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test --dart-define=FLUTTER_TEST_ENV=true test/purchase_code_call_sites_test.dart
//
// The three sale-time purchase-code prompts: the POS cart, Payments and the
// payment confirmation page. Each must ask only when the branch requires the
// code, and sign the sale exactly once, with the code or (on Cancel, for
// Payments and the confirmation page) without it.

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

class _MockRouterService extends Mock implements RouterService {}

class _FakeModel extends Fake implements CoreViewModel {
  @override
  bool handlingConfirm = false;
}

ITransaction _sale(String id) => ITransaction(
  id: id,
  branchId: 'branch-1',
  agentId: 'agent-1',
  status: COMPLETE,
  transactionType: 'sale',
  paymentType: 'CASH',
  cashReceived: 3000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 11),
  isIncome: true,
  isExpense: false,
  subTotal: 3000,
  customerId: 'customer-1',
  customerTin: '999941411',
);

Ebm _ebm({required bool purchaseCodeRequired}) => Ebm(
  bhfId: '00',
  tinNumber: 123456789,
  dvcSrlNo: 'dvc',
  businessId: 'biz-1',
  branchId: 'branch-1',
  mrc: 'mrc',
  taxServerUrl: 'https://ebm.example',
  purchaseCodeRequired: purchaseCodeRequired,
);

// --- POS cart host -----------------------------------------------------------

class _CartHost extends ConsumerStatefulWidget {
  const _CartHost({super.key});

  @override
  ConsumerState<_CartHost> createState() => _CartHostState();
}

class _CartHostState extends ConsumerState<_CartHost>
    with TextEditingControllersMixin, TransactionMixinOld, PreviewCartMixin {
  /// When set, RRA's answer for each code: null signs it, else the error.
  /// Left null, the real bloc runs (and fails at the first box read).
  Future<String?> Function(String code)? rra;
  final codes = <String>[];

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  PurchaseCodeFormBloc createPurchaseCodeFormBloc({
    required Function onComplete,
    required double amount,
    required double discount,
    required String paymentType,
    required ITransaction transaction,
    required BuildContext dialogContext,
    required Future<bool> sendDigitalReceiptFuture,
    Customer? customer,
    double creditTenderAmount = 0.0,
  }) {
    final answer = rra;
    if (answer == null) {
      return super.createPurchaseCodeFormBloc(
        onComplete: onComplete,
        amount: amount,
        discount: discount,
        paymentType: paymentType,
        transaction: transaction,
        dialogContext: dialogContext,
        sendDigitalReceiptFuture: sendDigitalReceiptFuture,
        customer: customer,
        creditTenderAmount: creditTenderAmount,
      );
    }
    return _RraBloc(
      answer: answer,
      codes: codes,
      formKey: formKey,
      countryCodeController: countryCodeController,
      onComplete: onComplete,
      transaction: transaction,
      context: dialogContext,
    );
  }
}

/// Answers like `finalizePayment`: on RRA success it completes the sale
/// (calls onComplete); else it returns RRA's error. A throwing [answer] is a
/// signing that failed. The bloc's own `onSubmitting` does the rest.
class _RraBloc extends PurchaseCodeFormBloc {
  _RraBloc({
    required this.answer,
    required this.codes,
    required super.formKey,
    required super.countryCodeController,
    required super.onComplete,
    required super.transaction,
    required super.context,
  }) : super(
         customerNameController: TextEditingController(),
         amount: 3000,
         discount: 0,
         paymentType: 'CASH',
       );

  final Future<String?> Function(String code) answer;
  final List<String> codes;

  @override
  Future<RwApiResponse> finalizePayment({
    String? purchaseCode,
    required String paymentType,
    required ITransaction transaction,
    String? categoryId,
    required String transactionType,
    required double amount,
    required BuildContext context,
    required GlobalKey<FormState> formKey,
    required TextEditingController customerNameController,
    required Function onComplete,
    required TextEditingController countryCodeController,
    void Function()? onSuccess,
    required double discount,
    List<TransactionItem>? preloadedLineItemsForCollectPayment,
    bool skipTransactionPersist = false,
    bool deferPersistTaxReceiptFields = false,
    bool sendDigitalReceipt = false,
    Customer? customer,
    double creditTenderAmount = 0.0,
  }) async {
    codes.add(purchaseCode!);
    final error = await answer(purchaseCode);
    if (error != null) return RwApiResponse(resultCd: '910', resultMsg: error);
    onComplete();
    return RwApiResponse(resultCd: '000', resultMsg: 'Signed');
  }
}

// --- Payments, with signing recorded instead of sent to RRA ------------------

class _TestPayments extends Payments {
  _TestPayments(ITransaction transaction)
    : super(
        transaction: transaction,
        isIncome: true,
        categoryId: 'cat-1',
        transactionType: 'sale',
      );

  @override
  PaymentsState createState() => _TestPaymentsState();
}

class _TestPaymentsState extends PaymentsState {
  final signed = <String?>[];
  Completer<void>? signing;

  /// Runs the real signing, which fails in tests at the first box read.
  bool realSigning = false;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  Future<void> handleReceiptGeneration([String? purchaseCode]) async {
    signed.add(purchaseCode);
    if (realSigning) return super.handleReceiptGeneration(purchaseCode);
    await signing?.future;
    // Signed: closes the purchase-code dialog, as the real one does.
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }
}

// --- Payment confirmation, with signing recorded -----------------------------

class _TestConfirmation extends PaymentConfirmation {
  const _TestConfirmation({required super.transaction});

  @override
  PaymentConfirmationState createState() => _TestConfirmationState();
}

class _TestConfirmationState extends PaymentConfirmationState {
  final signed = <({String? code, FilterType type, bool closeDialog})>[];

  /// Runs the real signing, which fails in tests at the first box read
  /// unless [tax] answers for RRA.
  bool realSigning = false;
  _RecordingTax? tax;

  @override
  TaxController<ITransaction> taxControllerFor(ITransaction transaction) =>
      tax ?? super.taxControllerFor(transaction);

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  Future<void> handleReceiptGeneration({
    String? purchaseCode,
    required FilterType filterType,
    bool closeDialog = true,
  }) async {
    signed.add((
      code: purchaseCode,
      type: filterType,
      closeDialog: closeDialog,
    ));
    if (realSigning) {
      return super.handleReceiptGeneration(
        purchaseCode: purchaseCode,
        filterType: filterType,
        closeDialog: closeDialog,
      );
    }
    if (closeDialog && mounted) Navigator.of(context).pop();
  }
}

/// Stands in for RRA: records what `handleReceipt` was asked to sign.
class _RecordingTax extends Fake implements TaxController<ITransaction> {
  final signed = <({String? code, FilterType type})>[];

  @override
  Future<ReceiptHandleResult> handleReceipt({
    bool skiGenerateRRAReceiptSignature = false,
    String? purchaseCode,
    void Function()? onSuccess,
    required FilterType filterType,
    bool persistReceiptTransactionFields = true,
    bool skipPresentation = false,
    bool deferPresentation = false,
    bool signOnly = false,
    bool presentationOnly = false,
    RwApiResponse? signedResponse,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceiptForPdf,
    Customer? customer,
  }) async {
    signed.add((code: purchaseCode, type: filterType));
    return (
      response: RwApiResponse(resultCd: '000', resultMsg: 'Signed'),
      bytes: null,
      presentationReceipt: null,
      deferredPersist: null,
    );
  }
}

Finder get _dialog => find.byType(PurchaseCodeDialog);
Finder get _field => find.byType(TextField);
Finder get _submit => find.widgetWithText(FilledButton, 'Submit');
Finder get _cancel => find.widgetWithText(OutlinedButton, 'Cancel');

void main() {
  late _MockBox box;
  late _MockCapella capella;
  late _MockSyncStrategy strategy;

  setUpAll(() => registerFallbackValue(Strategy.capella));

  setUp(() async {
    await getIt.reset();
    box = _MockBox();
    capella = _MockCapella();
    strategy = _MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(KeyPadService());
    getIt.registerSingleton<Crash>(CrashlitycsTalkerObserverUnsupported());
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.getStrategy(any())).thenReturn(capella);
    when(() => strategy.current).thenReturn(capella);
    if (locator.isRegistered<RouterService>()) {
      locator.unregister<RouterService>();
    }
    locator.registerSingleton<RouterService>(_MockRouterService());

    when(() => box.getBranchId()).thenReturn('branch-1');
    when(() => box.isProformaMode()).thenReturn(false);
    when(() => box.isTrainingMode()).thenReturn(false);
    when(() => box.bhfId()).thenAnswer((_) async => '00');
  });

  tearDown(() {
    if (locator.isRegistered<RouterService>()) {
      locator.unregister<RouterService>();
    }
  });

  void branchRequiresCode(bool required) {
    when(
      () => capella.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => _ebm(purchaseCodeRequired: required));
  }

  Widget app(Widget home, {ProviderContainer? container}) {
    final child = MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      home: Scaffold(body: home),
    );
    return container == null
        ? ProviderScope(
            overrides: [
              pendingTransactionStreamProvider(
                isExpense: false,
              ).overrideWith((ref) => const Stream<ITransaction>.empty()),
            ],
            child: child,
          )
        : UncontrolledProviderScope(container: container, child: child);
  }

  group('POS cart', () {
    late ProviderContainer container;
    final hostKey = GlobalKey<_CartHostState>();

    setUp(() => container = ProviderContainer());
    tearDown(() => container.dispose());

    var completed = 0;
    setUp(() => completed = 0);

    Future<Future<bool?>> ask(
      WidgetTester tester,
      ITransaction sale, {
      Future<String?> Function(String code)? rra,
    }) async {
      tester.view.physicalSize = const Size(1600, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(_CartHost(key: hostKey), container: container),
      );
      final host = hostKey.currentState!..rra = rra;
      host.codes.clear();
      final result = host.additionalInformationIsRequiredToCompleteTransaction(
        paymentType: 'CASH',
        amount: 3000,
        transaction: sale,
        discount: 0,
        onComplete: () => completed++,
        context: host.context,
      );
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('success completes the sale once and closes the dialog', (
      tester,
    ) async {
      final rra = Completer<String?>();
      final result = await ask(
        tester,
        _sale('txn-cart-ok'),
        rra: (_) => rra.future,
      );

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pump();
      expect(container.read(isProcessingProvider), isTrue);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      rra.complete(null);
      await tester.pumpAndSettle();

      expect(await result, isTrue);
      expect(completed, 1);
      expect(hostKey.currentState!.codes, ['123456']);
      expect(container.read(isProcessingProvider), isFalse);
      expect(DigitalReceiptService.isQueuedForSms('txn-cart-ok'), isTrue);
      expect(_dialog, findsNothing);
    });

    testWidgets('an RRA failure frees the till and the code can be retried', (
      tester,
    ) async {
      final result = await ask(
        tester,
        _sale('txn-cart-retry'),
        rra: (code) async => code == '000000' ? 'Invalid purchase code' : null,
      );

      await tester.enterText(_field, '000000');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(container.read(isProcessingProvider), isFalse);
      expect(find.text('Invalid purchase code'), findsOneWidget);
      expect(_dialog, findsOneWidget);
      expect(completed, 0);

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(await result, isTrue);
      expect(completed, 1);
      expect(hostKey.currentState!.codes, ['000000', '123456']);
      expect(container.read(isProcessingProvider), isFalse);
    });

    testWidgets('Cancel stops the sale without signing it', (tester) async {
      final result = await ask(tester, _sale('txn-cart-cancel'));
      expect(_dialog, findsOneWidget);

      await tester.tap(_cancel);
      await tester.pumpAndSettle();

      expect(await result, isFalse);
      expect(_dialog, findsNothing);
      expect(completed, 0);
      expect(DigitalReceiptService.isQueuedForSms('txn-cart-cancel'), isFalse);
    });

    testWidgets('a failed signing stays in the dialog and frees the till', (
      tester,
    ) async {
      // No business on the box: finalizePayment fails before it reaches RRA.
      when(() => box.getBusinessId()).thenReturn(null);
      final result = await ask(tester, _sale('txn-cart-fail'));

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(find.text('Business ID or Branch ID not found'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(container.read(isProcessingProvider), isFalse);
      expect(_dialog, findsOneWidget);

      await tester.tap(_cancel);
      await tester.pumpAndSettle();
      expect(await result, isFalse);
    });

    // #1057: Cancel during signing closed the bloc while the sale kept
    // signing, so isProcessing never stopped.
    testWidgets('while signing, Cancel and back do nothing; the sale settles '
        'and frees the till', (tester) async {
      final rra = Completer<String?>();
      final result = await ask(
        tester,
        _sale('txn-cart-busy'),
        rra: (_) => rra.future,
      );

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pump();
      expect(container.read(isProcessingProvider), isTrue);

      expect(tester.widget<OutlinedButton>(_cancel).onPressed, isNull);
      await tester.tap(_cancel, warnIfMissed: false);
      await tester.binding.handlePopRoute();
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(_dialog, findsOneWidget);
      expect(container.read(isProcessingProvider), isTrue);

      rra.complete(null);
      await tester.pumpAndSettle();

      expect(await result, isTrue);
      expect(completed, 1);
      expect(container.read(isProcessingProvider), isFalse);
      expect(_dialog, findsNothing);
    });

    for (final outcome in ['signed', 'rejected', 'failed']) {
      testWidgets('processing stops when signing settles ($outcome) after '
          'the dialog is gone', (tester) async {
        final rra = Completer<String?>();
        final result = await ask(
          tester,
          _sale('txn-cart-gone-$outcome'),
          rra: (_) => rra.future,
        );

        await tester.enterText(_field, '123456');
        await tester.pump();
        await tester.tap(_submit);
        await tester.pump();
        expect(container.read(isProcessingProvider), isTrue);

        // Something else closes the dialog (and the bloc) mid-sign.
        Navigator.of(tester.element(_dialog)).pop(false);
        await tester.pumpAndSettle();
        expect(await result, isFalse);
        expect(_dialog, findsNothing);
        expect(container.read(isProcessingProvider), isTrue);

        switch (outcome) {
          case 'signed':
            rra.complete(null);
          case 'rejected':
            rra.complete('Invalid purchase code');
          default:
            rra.completeError(Exception('VSDC offline'));
        }
        await tester.pumpAndSettle();

        expect(container.read(isProcessingProvider), isFalse);
        expect(completed, outcome == 'signed' ? 1 : 0);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a sale without a TIN never asks', (tester) async {
      final result = await ask(
        tester,
        _sale('txn-cart-notin')..customerTin = '',
      );
      expect(_dialog, findsNothing);
      expect(await result, isNull);
    });
  });

  group('Payments', () {
    setUp(() {
      when(
        () => capella.collectPayment(
          countryCode: any(named: 'countryCode'),
          branchId: any(named: 'branchId'),
          isProformaMode: any(named: 'isProformaMode'),
          isTrainingMode: any(named: 'isTrainingMode'),
          bhfId: any(named: 'bhfId'),
          cashReceived: any(named: 'cashReceived'),
          transaction: any(named: 'transaction'),
          categoryId: any(named: 'categoryId'),
          transactionType: any(named: 'transactionType'),
          isIncome: any(named: 'isIncome'),
          paymentType: any(named: 'paymentType'),
          discount: any(named: 'discount'),
          directlyHandleReceipt: any(named: 'directlyHandleReceipt'),
        ),
      ).thenAnswer((_) async => _sale('txn-pay'));
    });

    /// Starts Confirm Payment. The returned future ends when the page has
    /// left (or would have).
    Future<(_TestPaymentsState, Future<void>)> pay(WidgetTester tester) async {
      registerFallbackValue(_sale('fallback'));
      await tester.pumpWidget(app(_TestPayments(_sale('txn-pay'))));
      final state = tester.state<_TestPaymentsState>(
        find.byType(_TestPayments),
      );
      state.paymentType = 'CASH';
      final paid = state.confirmPayment(
        model: _FakeModel(),
        isIncome: true,
        transactionType: 'sale',
        categoryId: 'cat-1',
      );
      await tester.pumpAndSettle();
      return (state, paid);
    }

    _MockRouterService router() =>
        locator<RouterService>() as _MockRouterService;

    testWidgets('a branch that needs no code signs at once, without one', (
      tester,
    ) async {
      branchRequiresCode(false);
      final (state, paid) = await pay(tester);
      await paid;

      expect(_dialog, findsNothing);
      expect(state.signed, [null]);
      verify(() => router().back()).called(1);
    });

    testWidgets('Submit signs once with the code', (tester) async {
      branchRequiresCode(true);
      final (state, _) = await pay(tester);
      expect(_dialog, findsOneWidget);
      expect(state.signed, isEmpty);

      state.signing = Completer<void>();
      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pump();
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      await tester.tap(_cancel, warnIfMissed: false);
      await tester.pump();
      expect(state.signed, ['123456']);

      state.signing!.complete();
      await tester.pumpAndSettle();
      expect(state.signed, ['123456']);
    });

    testWidgets(
      'a signing error shows in a snackbar and the dialog stays open',
      (tester) async {
        branchRequiresCode(true);
        when(() => box.customerName()).thenThrow(Exception('RRA said no'));
        final (state, _) = await pay(tester);
        state.realSigning = true;

        await tester.enterText(_field, '123456');
        await tester.pump();
        await tester.tap(_submit);
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text('RRA said no'),
          ),
          findsOneWidget,
        );
        expect(_dialog, findsOneWidget);
        expect(state.signed, ['123456']);
      },
    );

    // RRA signed the sale (TaxController writes receiptNumber onto the same
    // object), then a later step threw. A retry would sign it again: a
    // second fiscal sale with a new invoice number.
    testWidgets('a failure after RRA signed closes the dialog and leaves '
        'the page: the sale is never signed twice', (tester) async {
      branchRequiresCode(true);
      final (state, paid) = await pay(tester);
      var left = false;
      unawaited(paid.then((_) => left = true));
      state.realSigning = true;
      when(() => box.customerName()).thenAnswer((_) {
        state.widget.transaction.receiptNumber = 42;
        throw Exception('Receipt PDF failed');
      });

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Receipt PDF failed'),
        ),
        findsOneWidget,
      );
      expect(_dialog, findsNothing);
      expect(left, isTrue);
      expect(state.signed, ['123456']);
      verify(() => box.customerName()).called(1);
      verify(() => router().back()).called(1);
    });

    testWidgets('Submit on a sale RRA already signed closes without '
        'signing again', (tester) async {
      branchRequiresCode(true);
      final (state, paid) = await pay(tester);
      var left = false;
      unawaited(paid.then((_) => left = true));
      state.realSigning = true;
      state.widget.transaction.receiptNumber = 42;
      when(() => box.customerName()).thenThrow(Exception('signed again'));

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
      expect(_dialog, findsNothing);
      expect(left, isTrue);
      verifyNever(() => box.customerName());
      verify(() => router().back()).called(1);
    });

    testWidgets('Cancel signs once, without the code', (tester) async {
      branchRequiresCode(true);
      final (state, _) = await pay(tester);

      state.signing = Completer<void>();
      await tester.tap(_cancel);
      await tester.pump();
      await tester.tap(_cancel, warnIfMissed: false);
      await tester.pump();
      state.signing!.complete();
      await tester.pumpAndSettle();

      expect(state.signed, [null]);
    });

    testWidgets('a tap outside, back or Esc keeps the dialog: the sale '
        'never leaves unsigned', (tester) async {
      branchRequiresCode(true);
      final (state, _) = await pay(tester);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(_dialog, findsOneWidget);
      expect(state.signed, isEmpty);
      verifyNever(() => router().back());
    });

    // #1056: the page used to leave at once, under the open dialog.
    for (final submit in [true, false]) {
      testWidgets('leaves the page once, after '
          '${submit ? 'Submit' : 'Cancel'} has signed', (tester) async {
        branchRequiresCode(true);
        final (state, paid) = await pay(tester);
        var left = false;
        unawaited(paid.then((_) => left = true));

        expect(_dialog, findsOneWidget);
        verifyNever(() => router().back());

        state.signing = Completer<void>();
        if (submit) {
          await tester.enterText(_field, '123456');
          await tester.pump();
          await tester.tap(_submit);
        } else {
          await tester.tap(_cancel);
        }
        await tester.pump();
        // Still signing: the page stays, under the dialog.
        expect(_dialog, findsOneWidget);
        verifyNever(() => router().back());
        expect(left, isFalse);

        state.signing!.complete();
        await tester.pumpAndSettle();

        expect(_dialog, findsNothing);
        expect(left, isTrue);
        expect(state.signed, [submit ? '123456' : null]);
        verify(() => router().back()).called(1);
      });
    }
  });

  group('Payment confirmation', () {
    Future<(_TestConfirmationState, Future<void>)> confirm(
      WidgetTester tester,
      ITransaction sale,
    ) async {
      await tester.pumpWidget(app(_TestConfirmation(transaction: sale)));
      final state = tester.state<_TestConfirmationState>(
        find.byType(_TestConfirmation),
      );
      final shown = state.showDigitalReceiptDialog(state.context);
      await tester.pumpAndSettle();
      return (state, shown);
    }

    testWidgets('a branch that needs no code signs at once, without one', (
      tester,
    ) async {
      branchRequiresCode(false);
      final (state, shown) = await confirm(tester, _sale('txn-conf-off'));
      await shown;

      expect(_dialog, findsNothing);
      expect(state.signed, [
        (code: null, type: FilterType.NS, closeDialog: false),
      ]);
    });

    testWidgets('Submit queues the SMS and signs once with the typed code '
        '(#1055)', (tester) async {
      branchRequiresCode(true);
      final (state, shown) = await confirm(tester, _sale('txn-conf-code'));
      final tax = state.tax = _RecordingTax();
      state.realSigning = true;
      expect(_dialog, findsOneWidget);

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      await shown;

      expect(DigitalReceiptService.isQueuedForSms('txn-conf-code'), isTrue);
      expect(state.signed, [
        (code: '123456', type: FilterType.NS, closeDialog: true),
      ]);
      // The code reaches RRA's signing, not only handleReceiptGeneration.
      expect(tax.signed, [(code: '123456', type: FilterType.NS)]);
      expect(_dialog, findsNothing);
    });

    testWidgets('Cancel signs once, without the code', (tester) async {
      branchRequiresCode(true);
      final (state, shown) = await confirm(tester, _sale('txn-conf-skip'));
      final tax = state.tax = _RecordingTax();
      state.realSigning = true;

      await tester.tap(_cancel);
      await tester.pumpAndSettle();
      await shown;

      expect(state.signed, [
        (code: null, type: FilterType.NS, closeDialog: true),
      ]);
      // No code at all: RWTax never falls back to the box for a sale.
      expect(tax.signed, [(code: null, type: FilterType.NS)]);
      expect(DigitalReceiptService.isQueuedForSms('txn-conf-skip'), isFalse);
      expect(_dialog, findsNothing);
    });

    testWidgets(
      'a signing error shows in a snackbar and the dialog stays open',
      (tester) async {
        branchRequiresCode(true);
        when(() => box.customerName()).thenThrow(Exception('RRA said no'));
        final (state, _) = await confirm(tester, _sale('txn-conf-error'));
        state.realSigning = true;

        await tester.enterText(_field, '123456');
        await tester.pump();
        await tester.tap(_submit);
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text('RRA said no'),
          ),
          findsOneWidget,
        );
        expect(_dialog, findsOneWidget);
      },
    );

    testWidgets('a sale with no customer never asks', (tester) async {
      branchRequiresCode(true);
      final (state, shown) = await confirm(
        tester,
        _sale('txn-conf-walkin')..customerId = null,
      );
      await shown;
      expect(_dialog, findsNothing);
      expect(state.signed, isEmpty);
    });
  });
}
