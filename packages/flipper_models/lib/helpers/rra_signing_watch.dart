import 'package:flipper_models/helperModels/RwApiResponse.dart';

/// Follows one receipt to RRA and back, so that whoever asked for it always
/// knows whether RRA may have signed it.
class RraSigningWatch {
  const RraSigningWatch({required this.beforeSend, required this.onSigned});

  /// Runs right before each request. Throwing here stops it from being sent.
  final Future<void> Function() beforeSend;

  /// Runs the moment RRA has signed, before anything else can fail.
  final Future<void> Function(RwApiResponse reply) onSigned;
}
