/// The request never reached the server (refused, no route, connect timeout),
/// so nothing happened there and it is safe to send again.
///
/// Prints as a plain [Exception], as it did before it had a type.
class RequestNotSentException implements Exception {
  RequestNotSentException(this.message);
  final String message;
  @override
  String toString() => 'Exception: $message';
}

/// The server answered no, so nothing was done there and it is safe to send
/// again.
///
/// Prints as a plain [Exception], as it did before it had a type.
class RequestRefusedException implements Exception {
  RequestRefusedException(this.message);
  final String message;
  @override
  String toString() => 'Exception: $message';
}

/// The request was sent but its answer never came, or could not be read, so
/// the server may have done the work. Sending a receipt again after this can
/// sign it twice at RRA.
///
/// Prints as a plain [Exception], as it did before it had a type.
class RequestOutcomeUnknownException implements Exception {
  RequestOutcomeUnknownException(this.message);
  final String message;
  @override
  String toString() => 'Exception: $message';
}
