import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// RRA's VSDC answered `initializer/selectInitInfo` with an error code.
///
/// [message] is RRA's own `resultMsg`, so it can be shown to the cashier as
/// it is. Nothing else in initialisation throws this.
class EbmInitRejected implements Exception {
  const EbmInitRejected({required this.resultCd, required this.message});

  final String? resultCd;
  final String message;

  @override
  String toString() => 'EbmInitRejected($resultCd): $message';
}

/// No branch is active on this device, so there is no EBM row to initialise.
class EbmNoActiveBranch implements Exception {
  const EbmNoActiveBranch();

  @override
  String toString() => 'EbmNoActiveBranch: sign in to a branch first.';
}

/// What went wrong with an EBM initialisation, for choosing what to tell the
/// cashier.
enum EbmInitFailure {
  /// RRA said no; its message is in [EbmInitRejected.message].
  rejected,

  /// The EBM row or the VSDC did not answer in time, or the connection failed.
  unreachable,

  /// No active branch.
  noBranch,

  /// Anything else: no EBM row, an HTTP error, a body that is not RRA's.
  other,
}

EbmInitFailure classifyEbmInitError(Object error) {
  if (error is EbmInitRejected) return EbmInitFailure.rejected;
  if (error is EbmNoActiveBranch) return EbmInitFailure.noBranch;
  if (error is TimeoutException ||
      error is http.ClientException ||
      error is SocketException ||
      error is HandshakeException) {
    return EbmInitFailure.unreachable;
  }
  return EbmInitFailure.other;
}
