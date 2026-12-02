import 'package:flipper_dashboard/utils/ebm_receipt_gate.dart';
import 'package:flipper_models/mixins/TaxController.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/digital_receipt_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:stacked/stacked.dart';
import 'package:flipper_models/db_model_export.dart';
import 'customappbar.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:intl/intl.dart';
import 'package:flipper_ui/flipper_ui.dart';

class PaymentConfirmation extends StatefulHookConsumerWidget {
  const PaymentConfirmation({Key? key, required this.transaction})
    : super(key: key);
  final ITransaction transaction;

  @override
  PaymentConfirmationState createState() => PaymentConfirmationState();
}

class PaymentConfirmationState extends ConsumerState<PaymentConfirmation> {
  final _routerService = locator<RouterService>();
  bool _busy = false;
  final TextEditingController _controller = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  /// Stream may be empty when opening from Transactions (historical sale).
  ITransaction _resolveTransaction(AsyncValue<List<ITransaction>> watched) {
    final list = watched.asData?.value;
    if (list != null && list.isNotEmpty) return list.first;
    return widget.transaction;
  }

  bool _streamHasLiveTransaction(AsyncValue<List<ITransaction>> watched) {
    final list = watched.asData?.value;
    return list != null && list.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final currentTransaction = ref.watch(
      currentTransactionsByIdStream(widget.transaction.id),
    );
    return ViewModelBuilder<CoreViewModel>.reactive(
      viewModelBuilder: () => CoreViewModel(),
      builder: (context, model, child) {
        return SafeArea(
          top: false,
          child: Scaffold(
            appBar: CustomAppBar(
              isDividerVisible: false,
              title: context.flipperL10n.paymentTitle(
                widget.transaction.paymentType ?? '',
              ),
              icon: Icons.close,
              onPop: () => _routerService.clearStackAndShow(FlipperAppRoute()),
            ),
            body: buildBody(context, model, currentTransaction),
          ),
        );
      },
      onViewModelReady: (model) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => showDigitalReceiptDialog(context),
        );
      },
    );
  }

  Future<void> showDigitalReceiptDialog(BuildContext context) async {
    if (widget.transaction.customerId == null) return;
    final askPurchaseCode = await branchRequiresPurchaseCode();
    if (!mounted || !context.mounted) return;
    // A branch with `ebms.purchase_code_required` off never asks for the
    // buyer's purchase code: sign it the way Cancel does. There is no dialog
    // to close, so the confirmation page stays where it is.
    if (!askPurchaseCode) {
      await handleReceiptGeneration(
        filterType: FilterType.NS,
        closeDialog: false,
      );
      return;
    }
    showDialog(
      context: context,
      builder: (BuildContext context) {
        final double height = MediaQuery.of(context).size.height * 0.8;
        return AlertDialog(
          title: Text(context.flipperL10n.digitalReceipt),
          content: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(context.flipperL10n.needDigitalReceipt),
                  TextFormField(
                    controller: _controller,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.flipperL10n.purchaseCode,
                    ),
                    validator: (value) => value?.isEmpty ?? true
                        ? context.flipperL10n.pleaseEnterPurchaseCode
                        : null,
                    onFieldSubmitted: (value) {},
                    onSaved: (value) {},
                  ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            BoxButton(
              title: context.flipperL10n.submit,
              busy: _busy,
              onTap: () async {
                if (_formKey.currentState?.validate() ?? false) {
                  setState(() => _busy = true);
                  _formKey.currentState?.save();
                  await DigitalReceiptService.queueSmsAfterReceiptUpload(
                    widget.transaction.id,
                  );
                  await handleReceiptGeneration(
                    purchaseCode: _controller.text,
                    filterType: FilterType.NS,
                  );
                }
              },
            ),
            TextButton(
              child: Text(context.flipperL10n.cancel),
              onPressed: () async {
                await handleReceiptGeneration(filterType: FilterType.NS);
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> handleReceiptGeneration({
    String? purchaseCode,
    required FilterType filterType,
    bool closeDialog = true,
  }) async {
    try {
      await TaxController(
        object: widget.transaction,
      ).handleReceipt(filterType: filterType);
      if (closeDialog && mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _busy = false);
      showSnackBar(
        context,
        e.toString().split(': ').last,
        textColor: Colors.white,
        backgroundColor: Colors.red,
      );
    }
  }

  Widget buildBody(
    BuildContext context,
    CoreViewModel model,
    AsyncValue<List<ITransaction>> currentTransactionWatched,
  ) {
    return SizedBox(
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 200.0),
                  child: Icon(Icons.check, size: 44, color: Color(0xFF4CAF50)),
                ),
                const SizedBox(height: 51),
                Text(
                  context.flipperL10n.done,
                  style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w400,
                    fontSize: 20,
                    color: Colors.black,
                  ),
                ),
                const SizedBox(height: 40),
                Text(
                  '${ProxyService.box.defaultCurrency()} ${NumberFormat('#,###').format(widget.transaction.cashReceived)}',
                  style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w400,
                    fontSize: 18,
                    color: Colors.black,
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            bottom: 20,
            right: 0,
            left: 0,
            child: buildBottomButtons(
              context,
              model,
              currentTransactionWatched,
            ),
          ),
        ],
      ),
    );
  }

  Widget buildBottomButtons(
    BuildContext context,
    CoreViewModel model,
    AsyncValue<List<ITransaction>> currentTransactionWatched,
  ) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            buildOutlinedButton(
              onPressed: () async {
                final transaction = _resolveTransaction(
                  currentTransactionWatched,
                );
                if (transaction.ebmSynced == true) {
                  await TaxController(object: transaction).handleReceipt(
                    skiGenerateRRAReceiptSignature: true,
                    filterType: FilterType.NS,
                  );
                } else {
                  toast(context.flipperL10n.generatingReceiptWait);
                }
              },
              label: context.flipperL10n.receipt,
              color: Colors.green,
              sideColor: Colors.green,
            ),
            buildOutlinedButton(
              onPressed: () {},
              label: context.flipperL10n.addNote,
              color: Colors.black,
              sideColor: Color(0xFF4CAF50),
            ),
          ],
        ),
        const SizedBox(height: 13),
        buildPoweredByRow(),
        const SizedBox(height: 10),
        buildReturnToHomeButton(model, currentTransactionWatched),
      ],
    );
  }

  Widget buildOutlinedButton({
    required VoidCallback onPressed,
    required String label,
    required Color color,
    required Color sideColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 15.0),
      child: SizedBox(
        height: 60,
        width: 140,
        child: OutlinedButton(
          onPressed: onPressed,
          style: ButtonStyle(
            side: WidgetStateProperty.all<BorderSide>(
              BorderSide(color: sideColor),
            ),
            shape: WidgetStateProperty.resolveWith<OutlinedBorder>(
              (states) => RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10.0),
              ),
            ),
            backgroundColor: WidgetStateProperty.all<Color>(Colors.white),
            overlayColor: WidgetStateProperty.resolveWith<Color?>(
              (Set<WidgetState> states) => sideColor,
            ),
          ),
          child: Text(
            label,
            style: GoogleFonts.outfit(
              fontSize: 14,
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget buildPoweredByRow() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(context.flipperL10n.poweredBy),
        const SizedBox(width: 30),
        SizedBox(
          height: 21,
          width: 21,
          child: Image.asset("assets/logo.png", package: 'flipper_dashboard'),
        ),
      ],
    );
  }

  Widget buildReturnToHomeButton(
    CoreViewModel model,
    AsyncValue<List<ITransaction>> currentTransactionWatched,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 19.0),
      child: SizedBox(
        height: 60,
        width: double.infinity,
        child: BoxButton(
          disabled:
              _streamHasLiveTransaction(currentTransactionWatched) &&
              _resolveTransaction(currentTransactionWatched).ebmSynced != true,
          busy: model.handlingConfirm,
          onTap: () {
            model.handlingConfirm = true;
            _routerService.clearStackAndShow(FlipperAppRoute());
          },
          title: context.flipperL10n.returnToHome,
        ),
      ),
    );
  }
}
