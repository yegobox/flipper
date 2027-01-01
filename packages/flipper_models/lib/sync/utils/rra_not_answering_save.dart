import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';

/// A save that ended with RRA not answering, with where it was thrown.
typedef RraSilence = ({RraNotAnsweringException error, StackTrace stackTrace});

/// Runs [save]. Returns the [RraNotAnsweringException] it ended with, or
/// null when it succeeded; any other error is rethrown.
///
/// RRA not answering is not a failed save: the item is already saved on this
/// device and Flipper sends it to RRA by itself (the 60 s retry and the
/// background sweep). The caller finishes the save, then reports it.
Future<RraSilence?> rraNotAnsweringOf(Future<void> Function() save) async {
  try {
    await save();
    return null;
  } on RraNotAnsweringException catch (e, s) {
    return (error: e, stackTrace: s);
  }
}

/// Throws [silence] again with its own stack; does nothing for null.
void rethrowRraSilence(RraSilence? silence) {
  if (silence == null) return;
  Error.throwWithStackTrace(silence.error, silence.stackTrace);
}
