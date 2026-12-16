import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flipper_models/mixins/TaxController.dart';

/// Runs [printReceipt] for a delegated receipt and returns RRA's reply.
///
/// A copy or refund RRA signed but that did not print comes back as signed,
/// with [notPrinted] saying why: marking that job failed reads as unsigned,
/// and fulfilling it again signs a second receipt at RRA.
Future<({RwApiResponse response, String? notPrinted})> signDelegatedReceipt(
  Future<ReceiptHandleResult> Function() printReceipt,
) async {
  try {
    return (response: (await printReceipt()).response, notPrinted: null);
  } on ReceiptSignedNotPrintedException catch (e) {
    talker.warning(e.toString());
    return (response: e.response, notPrinted: e.toString());
  }
}
