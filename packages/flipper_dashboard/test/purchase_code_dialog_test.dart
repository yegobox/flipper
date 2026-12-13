import 'dart:async';

import 'package:flipper_dashboard/PurchaseCodeForm.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/purchase_code_dialog.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_form_bloc/flutter_form_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test --dart-define=FLUTTER_TEST_ENV=true test/purchase_code_dialog_test.dart
//
// The one purchase-code dialog behind refunds, copies and the three sale-time
// prompts. A sale must be signed exactly once and the dialog must never leave
// the till stuck behind a spinner.

class _MockBox extends Mock implements LocalStorage {}

class _MockContext extends Mock implements BuildContext {}

ITransaction _sale(String id) => ITransaction(
  id: id,
  branchId: 'b1',
  agentId: 'agent-1',
  status: 'pending',
  transactionType: 'sale',
  paymentType: 'CASH',
  cashReceived: 3000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 11),
  isIncome: true,
  isExpense: false,
  subTotal: 3000,
  customerTin: '999941411',
);

/// Answers like RRA without the network: [answer] returns null to sign the
/// sale, or the error RRA gave.
class _FakeSaleBloc extends PurchaseCodeFormBloc {
  _FakeSaleBloc(this.answer, {String transactionId = 'txn-sale'})
    : super(
        customerNameController: TextEditingController(),
        countryCodeController: TextEditingController(),
        formKey: GlobalKey<FormState>(),
        amount: 3000,
        discount: 0,
        paymentType: 'CASH',
        transaction: _sale(transactionId),
        context: _MockContext(),
        onComplete: () {},
      );

  final Future<String?> Function(String code) answer;
  final codes = <String>[];

  @override
  void onSubmitting() async {
    codes.add(purchaseCode.value);
    final error = await answer(purchaseCode.value);
    if (error == null) {
      emitSuccess();
    } else {
      purchaseCode.addFieldError(error);
      emitFailure();
    }
  }
}

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: FlipperLocalizationDelegates.delegates,
  supportedLocales: FlipperLocalizationDelegates.supportedLocales,
  home: Scaffold(body: home),
);

/// A button that opens [open] and records what the dialog popped.
class _Opener extends StatelessWidget {
  const _Opener(this.open, this.results);

  final Future<Object?> Function(BuildContext context) open;
  final List<Object?> results;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () async => results.add(await open(context)),
    child: const Text('open'),
  );
}

Finder get _field => find.byType(TextField);
Finder get _submit => find.widgetWithText(FilledButton, 'Submit');
Finder get _cancel => find.widgetWithText(OutlinedButton, 'Cancel');

FilledButton _submitButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byType(FilledButton));

OutlinedButton _cancelButton(WidgetTester tester) =>
    tester.widget<OutlinedButton>(find.byType(OutlinedButton));

Future<void> _open(
  WidgetTester tester,
  Future<Object?> Function(BuildContext context) open,
  List<Object?> results,
) async {
  await tester.pumpWidget(_app(_Opener(open, results)));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    await getIt.reset();
    // PurchaseCodeFormBloc's TransactionMixinOld reads it on construction.
    getIt.registerSingleton<KeyPadService>(KeyPadService());
  });

  group('PurchaseCodeDialog, plain', () {
    testWidgets('pops the trimmed code, and only once there is one', (
      tester,
    ) async {
      final results = <Object?>[];
      await _open(tester, (c) => PurchaseCodeDialog.show(c), results);

      expect(find.text('Enter Purchase Code'), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNull);

      // Enter on an empty field does nothing.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.byType(PurchaseCodeDialog), findsOneWidget);

      await tester.enterText(_field, '  123456  ');
      await tester.pump();
      expect(_submitButton(tester).onPressed, isNotNull);

      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(find.byType(PurchaseCodeDialog), findsNothing);
      expect(results, ['123456']);
    });

    testWidgets('Enter submits the code', (tester) async {
      final results = <Object?>[];
      await _open(tester, (c) => PurchaseCodeDialog.show(c), results);

      await tester.enterText(_field, '654321');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(results, ['654321']);
    });

    testWidgets('Cancel pops null', (tester) async {
      final results = <Object?>[];
      await _open(tester, (c) => PurchaseCodeDialog.show(c), results);

      await tester.tap(_cancel);
      await tester.pumpAndSettle();
      expect(find.byType(PurchaseCodeDialog), findsNothing);
      expect(results, [null]);
    });

    testWidgets('actions are brand blue, never green', (tester) async {
      await _open(tester, (c) => PurchaseCodeDialog.show(c), []);
      await tester.enterText(_field, '123456');
      await tester.pump();

      final submit = _submitButton(tester).style!;
      expect(submit.backgroundColor!.resolve({}), PosTokens.blue);
      final cancel = _cancelButton(tester).style!;
      expect(cancel.foregroundColor!.resolve({}), PosTokens.blue);
    });
  });

  testWidgets('Submit stays reachable with the keyboard up on a short screen', (
    tester,
  ) async {
    // A phone in landscape with the keyboard open leaves ~120px.
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.reset);
    await _open(tester, (c) => PurchaseCodeDialog.show(c), []);

    expect(tester.takeException(), isNull);
    await tester.enterText(_field, '123456');
    await tester.pump();
    await tester.ensureVisible(_submit);
    await tester.pumpAndSettle();
    expect(_submit.hitTestable(), findsOneWidget);
  });

  group('PurchaseCodeDialog, action', () {
    testWidgets('Submit runs once behind a spinner, then closes', (
      tester,
    ) async {
      final signing = Completer<void>();
      final submitted = <String>[];
      final results = <Object?>[];
      await _open(
        tester,
        (c) => PurchaseCodeDialog.show(
          c,
          onSubmit: (code) async {
            submitted.add(code);
            await signing.future;
            if (c.mounted) Navigator.of(c).pop('signed');
          },
        ),
        results,
      );

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNull);
      expect(_cancelButton(tester).onPressed, isNull);
      expect(tester.widget<TextField>(_field).enabled, isFalse);

      // A second tap, Enter, the back button and the barrier all do nothing
      // while the sale is being signed.
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.binding.handlePopRoute();
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(find.byType(PurchaseCodeDialog), findsOneWidget);
      expect(submitted, ['123456']);

      signing.complete();
      await tester.pumpAndSettle();
      expect(find.byType(PurchaseCodeDialog), findsNothing);
      expect(results, ['signed']);
    });

    testWidgets('an RRA error shows under the field and Submit comes back', (
      tester,
    ) async {
      var attempts = 0;
      await _open(
        tester,
        (c) => PurchaseCodeDialog.show(
          c,
          onSubmit: (code) async {
            attempts++;
            throw Exception('Invalid purchase code');
          },
        ),
        [],
      );

      await tester.enterText(_field, '111111');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(find.text('Invalid purchase code'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_submitButton(tester).onPressed, isNotNull);
      expect(_cancelButton(tester).onPressed, isNotNull);
      expect(find.byType(PurchaseCodeDialog), findsOneWidget);

      // Typing a new code clears the error.
      await tester.enterText(_field, '222222');
      await tester.pump();
      expect(find.text('Invalid purchase code'), findsNothing);
      expect(attempts, 1);
    });

    testWidgets('Cancel runs onSkip once and closes nothing itself', (
      tester,
    ) async {
      final skipping = Completer<void>();
      var skips = 0;
      final results = <Object?>[];
      await _open(
        tester,
        (c) => PurchaseCodeDialog.show(
          c,
          onSubmit: (_) async {},
          onSkip: () async {
            skips++;
            await skipping.future;
            if (c.mounted) Navigator.of(c).pop();
          },
        ),
        results,
      );

      await tester.tap(_cancel);
      await tester.pump();
      expect(_cancelButton(tester).onPressed, isNull);
      await tester.tap(_cancel, warnIfMissed: false);
      await tester.pump();
      expect(skips, 1);

      skipping.complete();
      await tester.pumpAndSettle();
      expect(find.byType(PurchaseCodeDialog), findsNothing);
      expect(skips, 1);
      expect(results, [null]);
    });

    testWidgets('a failed Cancel shows its error and can be tried again', (
      tester,
    ) async {
      var skips = 0;
      await _open(
        tester,
        (c) => PurchaseCodeDialog.show(
          c,
          onSkip: () async {
            skips++;
            throw Exception('Printer offline');
          },
        ),
        [],
      );

      await tester.tap(_cancel);
      await tester.pumpAndSettle();
      expect(find.text('Printer offline'), findsOneWidget);
      expect(_cancelButton(tester).onPressed, isNotNull);
      expect(skips, 1);
    });

    testWidgets('an action that closes the dialog, then fails, is harmless', (
      tester,
    ) async {
      // onSubmit closes the dialog, then fails: nothing is left to update.
      await _open(
        tester,
        (c) => PurchaseCodeDialog.show(
          c,
          onSubmit: (_) async {
            Navigator.of(c).pop();
            throw Exception('after close');
          },
        ),
        [],
      );
      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(find.byType(PurchaseCodeDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('SalePurchaseCodeDialog', () {
    // Only the look: the cart's FormBlocListener does the work (see
    // purchase_code_call_sites_test.dart). These pin what the bloc's state
    // shows.
    Future<void> openSale(
      WidgetTester tester,
      _FakeSaleBloc bloc, {
      required List<String> cancels,
    }) async {
      await _open(
        tester,
        (c) => showDialog<bool>(
          context: c,
          barrierDismissible: false,
          builder: (_) => BlocProvider<PurchaseCodeFormBloc>.value(
            value: bloc,
            child: SalePurchaseCodeDialog(
              onCancel: () => cancels.add('cancel'),
            ),
          ),
        ),
        [],
      );
    }

    testWidgets('Submit sends the typed code to the bloc once', (tester) async {
      final rra = Completer<String?>();
      final bloc = _FakeSaleBloc((_) => rra.future);
      final cancels = <String>[];
      await openSale(tester, bloc, cancels: cancels);

      await tester.enterText(_field, '123456');
      await tester.pump();
      expect(bloc.purchaseCode.value, '123456');
      await tester.tap(_submit);
      await tester.pump();

      // The bloc is signing: spinner, field and Submit off, Enter ignored.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(_submitButton(tester).onPressed, isNull);
      expect(tester.widget<TextField>(_field).enabled, isFalse);
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(bloc.codes, ['123456']);

      // #1057: while signing, Cancel, back and the barrier do nothing.
      // Closing would close the bloc under a sale that still completes.
      expect(_cancelButton(tester).onPressed, isNull);
      await tester.tap(_cancel, warnIfMissed: false);
      await tester.binding.handlePopRoute();
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(cancels, isEmpty);
      expect(find.byType(PurchaseCodeDialog), findsOneWidget);

      // Settled: Cancel is back.
      rra.complete('Invalid purchase code');
      await tester.pumpAndSettle();
      expect(_cancelButton(tester).onPressed, isNotNull);
      await tester.tap(_cancel);
      await tester.pump();
      expect(cancels, ['cancel']);
      await bloc.close();
    });

    testWidgets('an RRA rejection shows under the field until edited', (
      tester,
    ) async {
      final bloc = _FakeSaleBloc((_) async => 'Invalid purchase code');
      await openSale(tester, bloc, cancels: []);

      await tester.enterText(_field, '000000');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(find.text('Invalid purchase code'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_submitButton(tester).onPressed, isNotNull);

      await tester.enterText(_field, '123456');
      await tester.pump();
      expect(find.text('Invalid purchase code'), findsNothing);
      await bloc.close();
    });

    testWidgets('an empty bloc submit never reaches RRA and leaves the '
        'dialog usable, with no error', (tester) async {
      final bloc = _FakeSaleBloc((_) async => null);
      await openSale(tester, bloc, cancels: []);

      // The dialog never submits an empty code, but the bloc may. form_bloc
      // goes Submitting -> SubmissionFailed -> Loaded, so nothing is shown.
      bloc.submit();
      await tester.pumpAndSettle();

      expect(bloc.codes, isEmpty);
      expect(bloc.state, isA<FormBlocLoaded<String, String>>());
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Required'), findsNothing);
      expect(tester.widget<TextField>(_field).enabled, isTrue);

      await tester.enterText(_field, '123456');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(bloc.codes, ['123456']);
      await bloc.close();
    });
  });

  group('TransactionRefundService.showPurchaseCodeDialog', () {
    late _MockBox box;

    setUp(() async {
      box = _MockBox();
      getIt.registerSingleton<LocalStorage>(box);
      when(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});
    });

    testWidgets('stores the code the cashier typed', (tester) async {
      final results = <Object?>[];
      await _open(
        tester,
        (c) => TransactionRefundService.showPurchaseCodeDialog(c),
        results,
      );
      await tester.enterText(_field, ' 123456 ');
      await tester.pump();
      await tester.tap(_submit);
      await tester.pumpAndSettle();

      expect(results, [true]);
      verify(
        () => box.writeString(key: 'purchaseCode', value: '123456'),
      ).called(1);
    });

    testWidgets('Cancel stores nothing', (tester) async {
      final results = <Object?>[];
      await _open(
        tester,
        (c) => TransactionRefundService.showPurchaseCodeDialog(c),
        results,
      );
      await tester.tap(_cancel);
      await tester.pumpAndSettle();

      expect(results, [false]);
      verifyNever(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
    });
  });
}
