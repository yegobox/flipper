import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/whatsapp_branch.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flipper_services/whatsapp_message_sync_service.dart';
import 'whatsapp_connection_provider.dart';

/// Do not merge branch conversations into the shared offline message collection:
/// a branch's own number keeps its inbox on the connector only, so the
/// device's Ditto copy holds other shops' threads, not this one's.
///
/// Long-poll while visible. Older connectors without revisions slow
/// from 5s to 30s, and an unchanged result is not yielded again, so the inbox
/// does not rebuild for nothing. Until the first result arrives, a failed poll
/// shows as an error (Flo offers Retry) while polling goes on; after that the
/// last threads stay on screen through transient failures. Errors only the
/// user can fix (sign in, permission, Local mode) stop the polling.
final whatsappDittoThreadsProvider =
    StreamProvider.autoDispose<List<WhatsAppDittoThread>>(
        (ref) => _pollInbox(ref,
            limit: 1000,
            live: true,
            build: WhatsAppDittoInbox.groupThreadsFromDocs),
        // The loop retries what is worth retrying. Riverpod's own retry
        // would rebuild on every published error, restarting polls the user
        // must fix first (sign in, permission).
        retry: (_, __) => null);

/// How many of the newest rows the unread signal reads.
const whatsappUnreadSignalLimit = 50;

/// The newest [whatsappUnreadSignalLimit] rows as chats, polled at the slow
/// pace without long-polling. The unread signal and Ask Flo's "Waiting for a
/// reply" list share this one poll, so the full inbox
/// ([whatsappDittoThreadsProvider]) runs only while Flo's inbox is on screen.
final whatsappRecentThreadsProvider =
    StreamProvider.autoDispose<List<WhatsAppDittoThread>>(
        (ref) => _pollInbox(ref,
            limit: whatsappUnreadSignalLimit,
            live: false,
            build: WhatsAppDittoInbox.groupThreadsFromDocs),
        retry: (_, __) => null);

/// The navigation rail's unread dot and Flo's Inbox tab count: each chat's
/// inbound message ids among the newest rows ([whatsappRecentThreadsProvider]).
final whatsappUnreadSignalProvider =
    StreamProvider.autoDispose<Map<String, List<String>>>((ref) {
  final signal = StreamController<Map<String, List<String>>>();
  ref.onDispose(signal.close);
  // Listen, not watch: each poll is one event, and a rebuild would replay it.
  ref.listen<AsyncValue<List<WhatsAppDittoThread>>>(
      whatsappRecentThreadsProvider,
      (_, next) => switch (next) {
            AsyncData(:final value) => signal.add({
                for (final thread in value)
                  thread.waId: inboundMessageIds(thread).toList(),
              }),
            AsyncError(:final error, :final stackTrace) =>
              signal.addError(error, stackTrace),
            _ => null,
          },
      fireImmediately: true);
  return signal.stream;
}, retry: (_, __) => null);

/// Customer messages a staff member can read: not ours, not imported history.
Iterable<String> inboundMessageIds(WhatsAppDittoThread thread) =>
    thread.messages
        .where((m) => !m.outbound && !m.imported && m.id.isNotEmpty)
        .map((m) => m.id);

/// Polls the connected branch's newest [limit] rows. [live] long-polls on the
/// connector's revision and speeds up after a change; otherwise every poll
/// waits the slowest pace.
Stream<T> _pollInbox<T>(
  Ref ref, {
  required int limit,
  required bool live,
  required T Function(List<Map<String, dynamic>> docs) build,
}) {
  final connection = ref.watch(whatsAppConnectionStateProvider).value;
  final phone = connection?.phoneNumberId;
  if (connection == null ||
      !connection.isConnected ||
      phone == null ||
      phone.isEmpty) {
    return Stream.value(build(const []));
  }
  final open = ref.watch(whatsappBranchOpenerProvider);
  final pace = ref.watch(whatsappInboxPaceProvider);
  final fastest = live ? pace.fastest : pace.slowest;
  final controller = StreamController<T>();
  var alive = true;
  WhatsAppBranchClient? client;
  ref.onDispose(() {
    alive = false;
    client?.close();
    controller.close();
  });
  unawaited(() async {
    String? revision;
    var wait = fastest;
    var loaded = false;
    int? last;
    try {
      while (alive) {
        try {
          final active = client ??= await open(connection.branchId);
          if (!alive) return;
          final docs = (await active.inbox(phone,
                  limit: limit,
                  after: revision,
                  onRevision: live ? (value) => revision = value : null))
              .where((row) => !WhatsAppDittoMessage.isDeletedDoc(row))
              .toList();
          if (!alive) return;
          final signature = inboxSignature(docs);
          if (!loaded || signature != last) {
            loaded = true;
            last = signature;
            wait = fastest;
            controller.add(build(docs));
          } else {
            wait = _slower(wait, pace.slowest);
          }
          if (revision != null && revision!.isNotEmpty) {
            wait = pace.fastest;
            continue;
          }
        } catch (e, stack) {
          revision = null;
          if (!alive) return;
          if (!loaded) controller.addError(e, stack);
          if (e is WhatsAppSetupError && e.terminal) return;
          // Offline or server busy: keep what is on screen and try again.
          wait = _slower(wait, pace.slowest);
        }
        await Future<void>.delayed(wait);
      }
    } finally {
      client?.close();
    }
  }());
  return controller.stream;
}

/// Opens the branch's connector client; tests swap it for a fake.
final whatsappBranchOpenerProvider =
    Provider<Future<WhatsAppBranchClient> Function(String branchId)>(
  (ref) => (branchId) => whatsappBranch(branchId: branchId),
);

/// Inbox poll pace: fastest after a change, slowest when quiet.
final whatsappInboxPaceProvider =
    Provider<({Duration fastest, Duration slowest})>(
  (ref) => (
    fastest: const Duration(seconds: 5),
    slowest: const Duration(seconds: 30)
  ),
);

Duration _slower(Duration wait, Duration slowest) {
  final next = wait * 2;
  return next > slowest ? slowest : next;
}

/// Changes when any message is added, edited, reacted to or deleted.
int inboxSignature(List<Map<String, dynamic>> docs) => Object.hashAll(
      docs.map(
        (row) => Object.hashAllUnordered(
          row.entries.map((e) => Object.hash(e.key, e.value?.toString())),
        ),
      ),
    );

final whatsappMessageSyncProvider = StateNotifierProvider<
    WhatsAppMessageSyncNotifier, AsyncValue<WhatsAppSyncState>>((ref) {
  ref.keepAlive();
  return WhatsAppMessageSyncNotifier();
});

class WhatsAppMessageSyncNotifier
    extends StateNotifier<AsyncValue<WhatsAppSyncState>> {
  WhatsAppMessageSyncService? _service;
  StreamSubscription<WhatsAppSyncState>? _stateSubscription;

  WhatsAppMessageSyncNotifier() : super(AsyncValue.loading()) {
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      await _stateSubscription?.cancel();
      _stateSubscription = null;

      final phoneNumberId = await resolveWhatsAppPhoneNumberId();
      if (phoneNumberId == null || phoneNumberId.isEmpty) {
        state = AsyncValue.data(WhatsAppSyncState.idle());
        return;
      }

      _service = WhatsAppMessageSyncService();
      await _service!.initialize(phoneNumberId);

      _stateSubscription = _service!.stateStream.listen((syncState) {
        state = AsyncValue.data(syncState);
      });
    } catch (e, stack) {
      state = AsyncValue.error(e, stack);
    }
  }

  Future<void> refresh() async {
    await _initialize();
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    _stateSubscription = null;
    _service?.dispose();
    super.dispose();
  }
}
