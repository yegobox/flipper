/// Receipt types TaxController signs as a new row of their own: copies (CS,
/// CR) and refunds (NR, TR). By the time such a receipt is shown or printed,
/// RRA has signed it and its row is saved.
const signedReceiptRowTypes = {'CS', 'CR', 'NR', 'TR'};

/// Whether a failure to show or print a [receiptType] receipt comes after
/// RRA signed it (see [ReceiptSignedNotPrintedException]).
bool printFailureFollowsSigning(String receiptType) =>
    signedReceiptRowTypes.contains(receiptType.trim().toUpperCase());

/// RRA signed the receipt and its row is saved, but it could not be shown or
/// printed (for example the PDF could not be written to Documents).
///
/// It is not a failed receipt: trying again signs a second receipt at RRA.
/// Callers record what was signed (a refund marks its sale refunded) and tell
/// the cashier to reprint it from Transaction Reports.
class ReceiptSignedNotPrintedException implements Exception {
  ReceiptSignedNotPrintedException({
    required this.receiptType,
    required this.cause,
  });

  final String receiptType;
  final Object cause;

  @override
  String toString() =>
      'Receipt $receiptType was signed with RRA but not printed: $cause';
}
