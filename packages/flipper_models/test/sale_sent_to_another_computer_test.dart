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

void main() {
  late _Capella capella;

  setUp(() async {
    await getIt.reset();
    registerFallbackValue(Strategy.capella);
    final box = _Box();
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

  testWidgets('nothing is laid out here', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    final reply =
        await _Pay(
          RwApiResponse(resultCd: '000', resultMsg: 'ok', delegated: true),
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

    expect(reply.delegated, isTrue);
    // Laying a receipt out starts by reading its lines.
    verifyNever(() => capella.activeBranch(branchId: any(named: 'branchId')));
  });
}
