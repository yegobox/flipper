import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/shared_store_observers.dart'
    show afterFirstPaint;
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// Registration attempts already scheduled or made, per Ditto instance, so a
/// new Ditto session (re-login) registers its own.
final Expando<Map<String, Future<void>>> _scheduledByDitto = Expando(
  'syncSubscriptionsAfterFirstPaint',
);

/// Registers the [dql] sync subscription on [ditto] once the screen that asked
/// for it has painted ([afterFirstPaint]), and never makes the caller wait.
///
/// [SharedSyncSubscriptions.register] is a synchronous FFI call on the UI
/// isolate that took up to 60 s on a till while Ditto synced. Called while a
/// screen's stream is created, it froze that screen before its first frame.
/// Local reads do not need the subscription; it only pulls peers' rows, so it
/// can wait for the paint.
///
/// The key is taken at once, so every caller before the paint schedules one
/// registration. A failed registration frees the key and the next caller tries
/// again. [label] names the caller in the failure log.
///
/// The returned future completes once the registration attempt has run,
/// whether it succeeded or failed; callers with the same key before the paint
/// share it. Screens and stream setup ignore it. Only a read that waits for
/// replication (`transactions(fetchRemote: true)`) awaits it, so its wait is
/// timed from when peers can start sending rows.
Future<void> registerSyncSubscriptionAfterFirstPaint(
  dynamic ditto,
  String dql, {
  Map<String, dynamic>? arguments,
  required String label,
}) {
  if (ditto == null) return Future<void>.value();
  final scheduled = _scheduledByDitto[ditto] ??= <String, Future<void>>{};
  final key = _keyFor(dql, arguments);
  return scheduled[key] ??= afterFirstPaint().then((_) {
    try {
      SharedSyncSubscriptions.register(ditto, dql, arguments: arguments);
    } catch (e, s) {
      // Let the next caller try again.
      scheduled.remove(key);
      talker.warning('$label: sync subscription failed: $e\n$s');
    }
  });
}

String _keyFor(String dql, Map<String, dynamic>? arguments) {
  final names = (arguments?.keys.toList() ?? <String>[])..sort();
  return [
    dql,
    for (final name in names) '$name=${arguments![name]}',
  ].join('\u0000');
}
