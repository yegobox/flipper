import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flipper_services/whatsapp_branch.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flipper_services/whatsapp_message_sync_service.dart';
import 'whatsapp_connection_provider.dart';

/// Do not merge branch conversations into the shared offline message collection.
///
/// Polls only while the inbox is on screen (autoDispose). A failed poll is
/// retried, never fatal; quiet inboxes slow from 5s to 30s, and an unchanged
/// result is not yielded again, so the inbox does not rebuild for nothing.
final whatsappDittoThreadsProvider =
    StreamProvider.autoDispose<List<WhatsAppDittoThread>>((ref) async* {
  final phone = ref.watch(whatsAppConnectionStateProvider).value?.phoneNumberId;
  if (phone == null) {
    yield const [];
    return;
  }
  final client = await whatsappBranch();
  if (!ref.mounted) {
    client.close();
    return;
  }
  ref.onDispose(client.close);
  const fastest = Duration(seconds: 5), slowest = Duration(seconds: 30);
  var wait = fastest;
  int? last;
  while (ref.mounted) {
    try {
      final result =
          await client.request('messages', query: {'phone_number_id': phone});
      if (!ref.mounted) return;
      final docs = (result['messages'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .where((row) =>
              row['phoneNumberId'] == phone &&
              !WhatsAppDittoMessage.isDeletedDoc(row))
          .toList();
      final signature = inboxSignature(docs);
      if (signature != last) {
        last = signature;
        wait = fastest;
        yield WhatsAppDittoInbox.groupThreadsFromDocs(docs);
      } else {
        wait = _slower(wait, slowest);
      }
    } catch (_) {
      // Offline or server busy: keep what is on screen and try again later.
      wait = _slower(wait, slowest);
    }
    await Future<void>.delayed(wait);
  }
});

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
