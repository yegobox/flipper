import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:supabase_models/brick/models/receipt.model.dart';

/// Receipt types TaxController signs as a new row of their own: copies (CS,
/// CR) and refunds (NR, TR). Once RRA has signed one, nothing that goes wrong
/// on the till may look like an unsigned receipt.
const signedReceiptRowTypes = {'CS', 'CR', 'NR', 'TR'};

/// Whether a failure after RRA signed a [receiptType] receipt (saving it,
/// showing it or printing it) must be reported as
/// [ReceiptSignedNotPrintedException] rather than as a failed receipt.
bool printFailureFollowsSigning(String receiptType) =>
    signedReceiptRowTypes.contains(receiptType.trim().toUpperCase());

/// Receipt types that may be signed with `signOnly`, which saves the receipt
/// later under the transaction it was signed from.
const signOnlyReceiptTypes = {'NS', 'TS', 'PS'};

/// Refuses `signOnly` for any other [receiptType]: a copy or refund has a row
/// of its own, and saving its receipt under the sale overwrote the sale's.
void checkSignOnlyReceiptType(String receiptType) {
  if (!signOnlyReceiptTypes.contains(receiptType.trim().toUpperCase())) {
    throw ArgumentError.value(
      receiptType,
      'receiptType',
      'signOnly is only for NS, TS and PS',
    );
  }
}

/// RRA signed the receipt, but it could not be saved in full, shown or
/// printed (for example the PDF could not be written to Documents).
///
/// It is not a failed receipt: trying again signs a second receipt at RRA.
/// Callers record what was signed (a refund marks its sale refunded) and
/// offer Print again, which prints [response] without calling RRA.
class ReceiptSignedNotPrintedException implements Exception {
  ReceiptSignedNotPrintedException({
    required this.receiptType,
    required this.cause,
    required this.response,
    this.receipt,
  });

  final String receiptType;
  final Object cause;

  /// RRA's signed reply: what Print again prints.
  final RwApiResponse response;

  /// The receipt to print, when there is one in hand. Left null, Print again
  /// reads the stored receipt.
  final Receipt? receipt;

  @override
  String toString() =>
      'Receipt $receiptType was signed with RRA but not printed: $cause';
}
