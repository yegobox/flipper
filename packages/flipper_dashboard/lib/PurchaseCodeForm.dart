import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/view_models/mixins/_transaction.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter_form_bloc/flutter_form_bloc.dart';
import 'package:flutter/material.dart';

class PurchaseCodeFormBloc extends FormBloc<String, String>
    with TransactionMixinOld {
  final TextFieldBloc purchaseCode = TextFieldBloc(
    validators: [FieldBlocValidators.required],
    asyncValidatorDebounceTime: const Duration(milliseconds: 300),
  );

  final double amount;
  final double discount;
  final String paymentType;
  final ITransaction transaction;
  final BuildContext context;
  final TextEditingController customerNameController;
  final TextEditingController countryCodeController;
  final GlobalKey<FormState> formKey;
  Function onComplete;

  /// Runs once each signing has settled, success or failure, even when the
  /// dialog (and with it this bloc) closed meanwhile. The POS cart stops
  /// `isProcessingProvider` here (#1057).
  VoidCallback? onSettled;
  final bool skipTransactionPersist;
  final Future<bool>? sendDigitalReceiptFuture;
  final Customer? customer;

  /// The CREDIT slice of [amount] — owed, not collected. See [finalizePayment].
  final double creditTenderAmount;

  PurchaseCodeFormBloc({
    required this.customerNameController,
    required this.countryCodeController,
    required this.formKey,
    required this.amount,
    required this.discount,
    required this.paymentType,
    required this.transaction,
    required this.context,
    required this.onComplete,
    this.skipTransactionPersist = false,
    this.sendDigitalReceiptFuture,
    this.customer,
    this.creditTenderAmount = 0.0,
  }) {
    addFieldBlocs(fieldBlocs: [purchaseCode]);
  }

  @override
  void onSubmitting() async {
    try {
      final sendDigitalReceipt = await sendDigitalReceiptFuture ?? false;
      final response = await finalizePayment(
        onComplete: onComplete,
        formKey: formKey,
        countryCodeController: countryCodeController,
        customerNameController: customerNameController,
        transactionType: TransactionType.sale,
        context: context,
        paymentType: paymentType,
        transaction: transaction,
        amount: amount,
        discount: discount,
        purchaseCode: purchaseCode.value,
        skipTransactionPersist: skipTransactionPersist,
        deferPersistTaxReceiptFields: skipTransactionPersist,
        sendDigitalReceipt: sendDigitalReceipt,
        customer: customer,
        creditTenderAmount: creditTenderAmount,
      );
      // Closed meanwhile: nothing is listening, and emitting would throw.
      if (isClosed) return;

      if (response.resultCd == "000") {
        emitSuccess();
      } else {
        purchaseCode.addFieldError(response.resultMsg);
        emitFailure();
      }
    } catch (e) {
      if (isClosed) return;
      // Extract only the specific part of the error message
      // Remove "Exception:" from the beginning of the error message if it exists
      final errorMessage = e.toString().replaceFirst(
        RegExp(r'^Exception:\s*'),
        '',
      );

      // Continue with your existing logic
      final regex = RegExp(
        r"size must be between 6 and 6\. rejected value: '(\d+)'",
      );
      final match = regex.firstMatch(errorMessage);

      if (match != null) {
        // Capture the exact part you want
        final capturedMessage =
            "size must be between 6 and 6. rejected value: '${match.group(1)}'";
        purchaseCode.addFieldError(capturedMessage);
      } else {
        // If the message format doesn't match, log the whole error
        purchaseCode.addFieldError("$errorMessage");
      }

      emitFailure(
        failureResponse: FlipperL10n.current.purchaseCodeErrorTryAgain,
      );
    } finally {
      onSettled?.call();
    }
  }
}
