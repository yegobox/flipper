import 'package:flipper_models/delegation/delegation_job.dart';

/// What the cashier needs to know about a receipt sent to another computer.
enum SentReceiptState {
  sending,
  printing,
  printed,

  /// The other computer is silent.
  noAnswer,
  notPrinted,

  /// RRA was not reached; the other computer keeps trying by itself.
  waitingForRra,
  notSigned,

  /// Nobody knows whether RRA signed it.
  unknown,

  /// Not even saved on this device.
  notSent,

  /// Someone sorted it out; nothing more to show.
  over;

  bool get isProblem => switch (this) {
    noAnswer ||
    notPrinted ||
    waitingForRra ||
    notSigned ||
    unknown ||
    notSent => true,
    _ => false,
  };

  /// How long the other computer may be silent. It says it has the receipt at
  /// once, but RRA and a printer may take their time.
  static Duration patience(SentReceiptState state) => state == sending
      ? const Duration(seconds: 10)
      : const Duration(minutes: 1);

  /// [silent] when nothing changed for as long as [patience].
  static SentReceiptState of(DelegationJob? job, {bool silent = false}) {
    if (job == null) return silent ? noAnswer : sending;
    return switch (job.step) {
      // An older version there only changes the status.
      null || DelegationStep.sent => switch (job.status) {
        'completed' || 'print_done' => printed,
        'failed' => unknown,
        'processing' => silent ? noAnswer : printing,
        _ => silent ? noAnswer : sending,
      },
      // Asked for once more, and not picked up yet.
      DelegationStep.printFailed || DelegationStep.signFailed
          when job.isAskedFor =>
        silent ? noAnswer : sending,
      DelegationStep.printFailed => notPrinted,
      DelegationStep.signFailed => job.keepsTrying ? waitingForRra : notSigned,
      DelegationStep.signUnknown => unknown,
      DelegationStep.printed => printed,
      DelegationStep.confirmed => over,
      _ => silent ? noAnswer : printing,
    };
  }
}
