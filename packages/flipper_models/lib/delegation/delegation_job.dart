import 'dart:convert';

import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/till_fallbacks.dart';

/// Where a delegated receipt is on the computer that signs and prints it.
///
/// Saved on the job itself, so a restart carries on from here instead of
/// starting over. Older versions ignore it and read `status`.
enum DelegationStep {
  /// Saved by the sender; no computer has answered yet.
  sent,

  /// The receiving computer has it. Nothing was sent to RRA.
  received,

  /// The request to RRA is out. Found after a restart, nobody knows whether
  /// RRA signed it.
  signing,

  /// RRA signed it; its reply is on the job. It is never sent again.
  signed,

  /// The signed receipt is saved on the sale (or its copy / refund row).
  saved,
  printing,
  printed,

  /// Signed, but no paper came out. Only the print is tried again.
  printFailed,

  /// Not signed: RRA refused it or was never reached. Safe to try again.
  signFailed,

  /// RRA may or may not have signed it. A person has to check.
  signUnknown,

  /// A person checked: RRA has it. There is nothing here to print.
  confirmed;

  static DelegationStep? parse(Object? value) {
    for (final step in values) {
      if (step.name == value) return step;
    }
    return null;
  }

  /// RRA has signed the receipt.
  bool get isSigned => switch (this) {
    signed || saved || printing || printed || printFailed || confirmed => true,
    _ => false,
  };

  /// The `status` older versions read. "completed" there means signed.
  String get status => switch (this) {
    sent => 'delegated',
    received || signing || signed || saved || printing => 'processing',
    printed || printFailed || confirmed => 'completed',
    signFailed || signUnknown => 'failed',
  };
}

/// One `transaction_delegations` document, read by the receiving computer.
///
/// `_id` is the sale's id, so a refund reuses the document its sale used. The
/// [step] therefore only counts when it was written for this [sentAt].
class DelegationJob {
  DelegationJob(this.doc);

  final Map<String, dynamic> doc;

  String get id => doc['_id'] as String? ?? doc['transactionId'] as String;
  String get transactionId => doc['transactionId'] as String? ?? id;
  String? get branchId => doc['branchId'] as String?;
  String get status => doc['status'] as String? ?? '';
  String get receiptType => (doc['receiptType'] as String? ?? '').toUpperCase();

  static const printKind = 'print';
  static const printQueued = 'print_queued';

  /// Finished on the computer that sent it; this one only prints it.
  bool get isPrintOnly => doc['kind'] == printKind;

  /// A small page to see that printing there works. Belongs to no sale.
  bool get isTest => isPrintOnly && doc['test'] == true;

  /// The receipt is finished, so it can be shown as well as printed.
  bool get hasPdf => isPrintOnly ? !isTest : signedReply != null;

  /// Newly sent, or someone asked for it again.
  bool get isAskedFor =>
      status == (isPrintOnly ? printQueued : DelegationStep.sent.status);

  /// The `status` to save for [step]. Print-only jobs have their own, which
  /// older versions do not know: they would sign the receipt again.
  String statusFor(DelegationStep step) => !isPrintOnly
      ? step.status
      : switch (step) {
          DelegationStep.sent => printQueued,
          DelegationStep.printed => 'print_done',
          DelegationStep.printFailed => 'print_failed',
          _ => 'print_working',
        };

  /// When the sender sent it. Together with [id] it names this job.
  String get sentAt => doc['delegatedAt'] as String? ?? '';
  String get key => '$id@$sentAt';

  /// The step written for *this* sending, or null when there is none: a new
  /// job, or one an older version handled.
  DelegationStep? get step =>
      doc['stepFor'] == sentAt ? DelegationStep.parse(doc['step']) : null;

  DateTime? get signedAt => DateTime.tryParse('${doc['signedAt']}');

  Map<String, dynamic> get data {
    final data = doc['additionalData'];
    return data is Map ? Map<String, dynamic>.from(data) : const {};
  }

  /// Older senders do not say; their values are then simply unknown.
  TillFallbacks get senderTill {
    final till = data['till'];
    return till is Map ? TillFallbacks.fromJson(till) : const TillFallbacks();
  }

  int? get originalInvoiceNumber =>
      (data['originalInvoiceNumber'] as num?)?.toInt();

  /// The row this receipt belongs to: the sale, or its copy / refund row.
  String? get receiptRowId => doc['receiptRowId'] as String?;

  /// RRA's reply, once signed. A print-only job is sent with it, so there it
  /// counts whatever the step says: without it a signed receipt would print as
  /// a plain one.
  RwApiResponse? get signedReply {
    final reply = doc['signedReply'];
    if (step == null && !isPrintOnly) return null;
    if (reply is! String || reply.isEmpty) return null;
    return RwApiResponse.fromJson(
      Map<String, dynamic>.from(jsonDecode(reply) as Map),
    )..usedInvcNo = (doc['signedInvcNo'] as num?)?.toInt();
  }

  /// Signed, but saving the receipt failed; it still has to be saved.
  bool get isUnsaved => step != null && doc['unsaved'] == true;

  /// Not signed, and the receiving computer keeps trying by itself.
  bool get keepsTrying => step != null && doc['keepsTrying'] == true;

  /// Someone asked for this very sending again after it failed.
  bool get isRetry => sentAt.isNotEmpty && doc['askedAgainFor'] == sentAt;

  /// Nobody here can tell whether RRA signed it: signing was cut off, or an
  /// older version failed without saying where. A person has to check first.
  bool get mayBeSigned =>
      !isPrintOnly &&
      (step == DelegationStep.signUnknown ||
          status == 'failed' && (step == null || step == DelegationStep.sent));

  /// Another computer may take it over without RRA getting it twice. One that
  /// keeps trying may be asking RRA right now.
  bool get canGoElsewhere => isPrintOnly
      ? step != DelegationStep.printed && step != DelegationStep.confirmed
      : step == DelegationStep.signFailed && !keepsTrying;

  /// Receipts RRA signs once per sale: the sale itself and its (always full)
  /// refund. Copies, training and proforma receipts can be made again.
  static bool signedOnce(String receiptType) =>
      const {'NS', 'NR'}.contains(receiptType.trim().toUpperCase());

  /// Where a [signedOnce] signature is kept when the sale's next receipt
  /// reuses the document.
  static String _signedKey(String type) => 'signed$type';

  /// Where a person's answer that RRA has this [signedOnce] receipt is kept.
  static String confirmedKey(String type) => 'confirmed$type';

  /// The [signedFields] of an earlier sending of this same receipt.
  Map<String, dynamic>? signedEarlier([String? type]) {
    final kept = doc[_signedKey(type ?? receiptType)];
    return kept is Map ? Map<String, dynamic>.from(kept) : null;
  }

  /// The fields that keep [reply] on the job.
  Map<String, dynamic> signedFields(
    RwApiResponse reply, {
    required DateTime at,
  }) {
    final fields = {
      'signedReply': jsonEncode(reply),
      'signedInvcNo': reply.usedInvcNo,
      'signedAt': at.toUtc().toIso8601String(),
    };
    return {
      ...fields,
      if (signedOnce(receiptType))
        _signedKey(receiptType): {...fields, 'subTotal': doc['subTotal']},
    };
  }

  /// Clears what an earlier job of the same sale left on the document.
  static Map<String, dynamic> freshStep(String sentAt) => {
    'step': DelegationStep.sent.name,
    'stepFor': sentAt,
    'signedReply': null,
    'signedInvcNo': null,
    'signedAt': null,
    'receiptRowId': null,
    'errorMessage': null,
    'completedAt': null,
    'processingDevice': null,
    'unsaved': null,
    'keepsTrying': null,
  };
}

/// What to do when a till sends a receipt for a sale that already has a job.
enum DelegationResend {
  /// No job in the way: save the new one.
  send,

  /// The same receipt is already on its way or signed. Sending it again could
  /// sign it twice.
  alreadySent,

  /// Another receipt of this sale is not signed yet; replacing it would lose
  /// it.
  busy,

  /// RRA may already have signed this one.
  unknown,

  /// The sale was already sent, with another total.
  changed,
}

/// Decides [DelegationResend] for a new [receiptType] receipt over [existing].
DelegationResend delegationResend({
  required DelegationJob? existing,
  required String receiptType,
  required DateTime now,
  double? subTotal,
}) {
  if (existing == null) return DelegationResend.send;
  final type = receiptType.trim().toUpperCase();
  final same = existing.receiptType == type;

  // The other computer has a sale as it was sent, and may have signed that.
  DelegationResend alreadySent(Object? sentTotal) =>
      type == 'NS' &&
          subTotal != null &&
          sentTotal is num &&
          (sentTotal - subTotal).abs() > 0.01
      ? DelegationResend.changed
      : DelegationResend.alreadySent;

  final signed = DelegationJob.signedOnce(type)
      ? existing.signedEarlier(type)
      : null;
  if (signed != null) return alreadySent(signed['subTotal']);

  if (existing.doc[DelegationJob.confirmedKey(type)] case final Map checked) {
    return alreadySent(checked['subTotal']);
  }

  final sentTotal = existing.doc['subTotal'];
  // A copy that failed can simply be made again, and is in nobody's way.
  final matters = DelegationJob.signedOnce(existing.receiptType);
  // Signed, but the other computer is still saving it: replacing it now would
  // leave the sale without its receipt.
  if (!same && matters && existing.isUnsaved) return DelegationResend.busy;
  if (existing.step == DelegationStep.signUnknown) {
    if (!matters) return DelegationResend.send;
    return same ? DelegationResend.unknown : DelegationResend.busy;
  }
  switch (existing.status) {
    case 'delegated':
      return same ? alreadySent(sentTotal) : DelegationResend.busy;
    case 'processing':
      // An older version that stopped halfway leaves "processing" for ever.
      final at = DateTime.tryParse('${existing.doc['updatedAt']}');
      final abandoned =
          existing.step == null &&
          at != null &&
          now.difference(at) > const Duration(minutes: 10);
      if (abandoned && !same) return DelegationResend.send;
      return same ? alreadySent(sentTotal) : DelegationResend.busy;
    case 'completed':
      return same && matters ? alreadySent(sentTotal) : DelegationResend.send;
    default:
      // Not signed yet. Replacing it with another receipt would lose it.
      return !same && matters && existing.step != null
          ? DelegationResend.busy
          : DelegationResend.send;
  }
}

/// The job was replaced or deleted, so a step for it was not saved.
class DelegationReplacedException implements Exception {
  const DelegationReplacedException();
  @override
  String toString() => 'This receipt was sent again meanwhile.';
}

/// The receipt cannot be handed to the other computer right now, so the sale
/// must not go on as if it had been.
class DelegationNotSentException implements Exception {
  const DelegationNotSentException.notSaved()
    : message =
          'This receipt could not be sent to the other computer, so the sale '
          'was not completed. Please try again.';

  const DelegationNotSentException.notSentToPrint()
    : message = 'The receipt could not be sent to the other computer to print.';

  const DelegationNotSentException.busy()
    : message =
          'Another receipt for this sale is still waiting on the other '
          'computer. Try again once it is done.';

  const DelegationNotSentException.changed()
    : message =
          'This sale was already sent to the other computer with a different '
          'total. Put it back as it was, or start a new sale.';

  const DelegationNotSentException.checkRra()
    : message =
          'The other computer lost RRA while signing this receipt. Check '
          'whether RRA has it before trying again.';

  final String message;
  @override
  String toString() => message;
}
