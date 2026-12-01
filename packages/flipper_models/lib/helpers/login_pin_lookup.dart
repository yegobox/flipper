/// The order behind `CoreSync.getPin`: this device's cache first, then the
/// server, and the cache again if the server can't be reached.
///
/// [localOnly] returns what the cache has (null on a miss) and never calls
/// [fetchRemote]. The PIN step relies on that to ask for the sign-in code
/// before any network lookup (`flipper_login/lib/pin_otp_request.dart`).
Future<P?> lookupLoginPin<P>({
  required bool localOnly,
  required Future<P?> Function() findLocal,
  required Future<P?> Function() fetchRemote,
}) async {
  if (localOnly) return findLocal();
  try {
    final local = await findLocal();
    if (local != null) return local;
    return await fetchRemote();
  } catch (_) {
    // Offline / network failure: reuse a previously cached PIN if present.
    final local = await findLocal();
    if (local != null) return local;
    rethrow;
  }
}
