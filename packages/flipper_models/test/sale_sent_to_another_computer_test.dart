import 'dart:typed_data';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_models/helpers/deferred_sale_receipt_persist.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/sale_sent_to_another_computer_test.dart --no-test-assets
//
// After sending a receipt to another computer, Pay went on to lay out a
// receipt it did not have, and failed without a word.

class _Box extends Mock implements LocalStorage {}

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Strategies extends Mock implements SyncStrategy {}

class _KeyPad extends Mock implements KeyPadService {}

class _Pay with TransactionMixinOld {
  _Pay(this.answer);
  final RwApiResponse answer;

  @override
  Future<
    ({
      RwApiResponse response,
      DeferredSaleReceiptPersist? deferredPersist,
      Receipt? presentationReceipt,
    })
  >
  handleReceiptGeneration({
    String? purchaseCode,
    ITransaction? transaction,
    required GlobalKey<FormState> formKey,
    void Function()? onSuccess,
    required BuildContext context,
    bool persistReceiptTransactionFields = true,
    bool sendDigitalReceipt = false,
    bool signOnly = false,
    bool presentationOnly = false,
    RwApiResponse? signedResponse,
    List<TransactionItem>? transactionItems,
    Receipt? presentationReceiptForPdf,
    Customer? customer,
  }) async =>
      (response: answer, deferredPersist: null, presentationReceipt: null);
}

/// Has a plain receipt to print, and notes when it goes to the printer dialog.
class _PlainReceipt extends _Pay {
  _PlainReceipt() : super(RwApiResponse(resultCd: '000', resultMsg: ''));
  int shown = 0;

  @override
  Future<Uint8List?> nonFiscalReceiptPdf(
    ITransaction transaction,
    List<TransactionItem> items,
  ) async => Uint8List.fromList([1]);

  @override
  Future<void> printing(
    Uint8List? bytes,
    BuildContext context, {
    ITransaction? transaction,
    List<TransactionItem>? transactionItems,
    bool alwaysShowPicker = false,
    String? pdfFilename,
    bool pickerIfAutoFails = false,
    String Function(String printerName)? notSentMessage,
  }) async => shown++;
}

void main() {
  late _Capella capella;
  late _Box box;

  setUp(() async {
    await getIt.reset();
    registerFallbackValue(Strategy.capella);
    box = _Box();
    capella = _Capella();
    final strategies = _Strategies();
    getIt.registerSingleton<KeyPadService>(_KeyPad());
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(() => strategies.getStrategy(any())).thenReturn(capella);
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.bhfId()).thenAnswer((_) async => '00');
    when(() => box.stopTaxService()).thenReturn(false);
    when(() => box.isProformaMode()).thenReturn(false);
    when(() => box.isTrainingMode()).thenReturn(false);
    when(
      () => box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => capella.isTaxEnabled(businessId: 'biz', branchId: 'b1'),
    ).thenAnswer((_) async => true);
    when(() => capella.ebm(branchId: 'b1', fetchRemote: false)).thenAnswer(
      (_) async => Ebm(
        bhfId: '00',
        tinNumber: 1,
        dvcSrlNo: 'dvc',
        businessId: 'biz',
        branchId: 'b1',
        mrc: 'mrc',
        taxServerUrl: 'http://vsdc/',
      ),
    );
  });
  tearDown(getIt.reset);

  for (final delegated in [true, false]) {
    testWidgets(
      delegated ? 'nothing is laid out here' : 'signed here: it is laid out',
      (tester) async {
        late BuildContext context;
        await tester.pumpWidget(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        );
        // Laying a receipt out starts by reading its lines; far enough.
        when(
          () => capella.activeBranch(branchId: any(named: 'branchId')),
        ).thenThrow(StateError('laid out'));
        Object? error;
        RwApiResponse? reply;
        try {
          final signed =
              await _Pay(
                RwApiResponse(
                  resultCd: '000',
                  resultMsg: 'ok',
                  delegated: delegated,
                ),
              ).finalizeSaleForHandover(
                transaction: ITransaction(
                  id: 'sale-1',
                  branchId: 'b1',
                  agentId: 'a1',
                  status: 'completed',
                  transactionType: 'sale',
                  paymentType: 'CASH',
                  cashReceived: 1,
                  customerChangeDue: 0,
                  updatedAt: DateTime(2026),
                  isIncome: true,
                  isExpense: false,
                ),
                context: context,
                items: const [],
              );
          reply = signed.response;
          // Handover completes the ticket before anything is laid out.
          verifyNever(
            () => capella.activeBranch(branchId: any(named: 'branchId')),
          );
          await signed.present();
        } catch (e) {
          error = e;
        }

        // Printing that fails never reaches the handover.
        expect(error, isNull);
        if (delegated) {
          expect(reply!.delegated, isTrue);
          verifyNever(
            () => capella.activeBranch(branchId: any(named: 'branchId')),
          );
        } else {
          verify(
            () => capella.activeBranch(branchId: any(named: 'branchId')),
          ).called(greaterThan(0));
        }
      },
    );
  }

  testWidgets('without EBM: printed only when asked, and never throws', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    when(
      () => capella.isTaxEnabled(businessId: 'biz', branchId: 'b1'),
    ).thenAnswer((_) async => false);
    when(
      () => capella.getBusiness(businessId: any(named: 'businessId')),
    ).thenThrow(StateError('laid out'));
    final signed = await _Pay(RwApiResponse(resultCd: '000', resultMsg: ''))
        .finalizeSaleForHandover(
          transaction: ITransaction(
            id: 'sale-1',
            branchId: 'b1',
            agentId: 'a1',
            status: 'awaitingHandover',
            transactionType: 'sale',
            paymentType: 'CASH',
            cashReceived: 1,
            customerChangeDue: 0,
            updatedAt: DateTime(2026),
            isIncome: true,
            isExpense: false,
          ),
          context: context,
          items: [
            TransactionItem(
              name: 'Soda',
              qty: 1,
              price: 1,
              discount: 0,
              prc: 1,
              ttCatCd: 'D',
            ),
          ],
        );
    expect(signed.response.resultCd, '001');
    expect(signed.response.delegated, isFalse);
    await signed.present();
  });

  testWidgets('without EBM: also printed when Tickets was closed', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    when(
      () => capella.isTaxEnabled(businessId: 'biz', branchId: 'b1'),
    ).thenAnswer((_) async => false);
    final model = _PlainReceipt();
    final signed = await model.finalizeSaleForHandover(
      transaction: ITransaction(
        id: 'sale-1',
        branchId: 'b1',
        agentId: 'a1',
        status: 'awaitingHandover',
        transactionType: 'sale',
        paymentType: 'CASH',
        cashReceived: 1,
        customerChangeDue: 0,
        updatedAt: DateTime(2026),
        isIncome: true,
        isExpense: false,
      ),
      context: context,
      items: [
        TransactionItem(
          name: 'Soda',
          qty: 1,
          price: 1,
          discount: 0,
          prc: 1,
          ttCatCd: 'D',
        ),
      ],
    );
    await signed.present();
    expect(model.shown, 1);

    await tester.pumpWidget(const SizedBox());
    clearInteractions(box);
    await tester.runAsync(signed.present);
    expect(model.shown, 1);
    // It looked for the saved printer instead.
    verify(() => box.readString(key: 'defaultPrinter')).called(1);
  });
}
