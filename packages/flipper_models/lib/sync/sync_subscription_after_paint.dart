import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/shared_store_observers.dart'
    show afterFirstPaint;
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';

/// Subscriptions already scheduled or registered, per Ditto instance, so a new
/// Ditto session (re-login) registers its own.
final Expando<Set<String>> _scheduledByDitto = Expando(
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
void registerSyncSubscriptionAfterFirstPaint(
  dynamic ditto,
  String dql, {
  Map<String, dynamic>? arguments,
  required String label,
}) {
  if (ditto == null) return;
  final scheduled = _scheduledByDitto[ditto] ??= <String>{};
  final key = _keyFor(dql, arguments);
  if (!scheduled.add(key)) return;
  unawaited(
    afterFirstPaint().then((_) {
      try {
        SharedSyncSubscriptions.register(ditto, dql, arguments: arguments);
      } catch (e, s) {
        // Let the next caller try again.
        scheduled.remove(key);
        talker.warning('$label: sync subscription failed: $e\n$s');
      }
    }),
  );
}

String _keyFor(String dql, Map<String, dynamic>? arguments) {
  final names = (arguments?.keys.toList() ?? <String>[])..sort();
  return [
    dql,
    for (final name in names) '$name=${arguments![name]}',
  ].join('\u0000');
}
