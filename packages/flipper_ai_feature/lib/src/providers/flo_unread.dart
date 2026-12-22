import 'dart:async';

import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../team/flo_team_controller.dart';
import 'whatsapp_connection_provider.dart';
import 'whatsapp_message_provider.dart';

/// The navigation rail's dot. Reads the light unread signal, never the full
/// inbox, so the rail does not keep customer messages loaded.
final floHasUnreadProvider = Provider.autoDispose<bool>((ref) {
  final team = ref.watch(floTeamUnreadProvider);
  return team > 0 || ref.watch(unreadWhatsAppChatCountProvider) > 0;
});

/// Where read ids are kept; tests swap it.
final floReadPrefsProvider = FutureProvider.autoDispose<SharedPreferences>(
    (ref) => SharedPreferences.getInstance());

final inboxReadKeyProvider = Provider.autoDispose<String?>((ref) {
  final link = ref.watch(whatsAppConnectionStateProvider).value;
  if (link == null || !link.isConnected || link.phoneNumberId == null)
    return null;
  final user = ProxyService.box.getUserId();
  if (user == null || user.isEmpty) return null;
  return 'flo.read.$user.${link.branchId}.${link.phoneNumberId}';
});

/// Only message IDs are stored. Delivery receipts for our outbound messages
/// don't describe whether a staff member has opened a customer chat.
class _ReadIds extends Notifier<Set<String>?> {
  @override
  Set<String>? build() {
    final key = ref.watch(inboxReadKeyProvider);
    if (key == null) return null;
    final prefs = ref.watch(floReadPrefsProvider).value;
    if (prefs == null) return null;
    return {...?prefs.getStringList(key)};
  }

  Future<void> _writes = Future.value();

  /// Saves before clearing: a failed write leaves the chat unread, so the
  /// next mark writes again. Marks run one at a time so none is lost.
  Future<void> mark(WhatsAppDittoThread thread) =>
      _writes = _writes.then((_) => _mark(thread));

  Future<void> _mark(WhatsAppDittoThread thread) async {
    final key = ref.read(inboxReadKeyProvider);
    final seen = state;
    if (key == null || seen == null) return;
    final ids = {...seen, ...inboundMessageIds(thread)};
    if (ids.length == seen.length) return;
    // The connector returns up to 1000 rows. Retain read IDs still in view
    // even when old chats are opened after newer ones.
    if (ids.length > 2000) {
      final threads = ref.read(whatsappDittoThreadsProvider).value;
      if (threads != null) ids.retainAll(threads.expand(inboundMessageIds));
    }
    final saved = await ref
        .read(floReadPrefsProvider)
        .requireValue
        .setStringList(key, ids.toList())
        .catchError((_) => false);
    if (saved && ref.mounted && ref.read(inboxReadKeyProvider) == key) {
      state = ids;
    }
  }
}

final _readIds =
    NotifierProvider.autoDispose<_ReadIds, Set<String>?>(_ReadIds.new);

Set<String> _unread(Map<String, Iterable<String>>? inbound, Set<String>? seen) {
  if (inbound == null || seen == null) return const {};
  return {
    for (final chat in inbound.entries)
      if (chat.value.any((id) => !seen.contains(id))) chat.key,
  };
}

/// Unread chats in Flo's open inbox, from its full threads.
final unreadWhatsAppChatsProvider = Provider.autoDispose<Set<String>>((ref) {
  final threads = ref.watch(whatsappDittoThreadsProvider).value;
  return _unread({
    for (final thread in threads ?? const <WhatsAppDittoThread>[])
      thread.waId: inboundMessageIds(thread),
  }, ref.watch(_readIds));
});

/// Unread chats among the newest rows, for the rail and Flo's Inbox tab.
final unreadWhatsAppChatCountProvider = Provider.autoDispose<int>((ref) =>
    _unread(ref.watch(whatsappUnreadSignalProvider).value, ref.watch(_readIds))
        .length);

Future<void> markWhatsAppRead(WidgetRef ref, WhatsAppDittoThread thread) =>
    ref.read(_readIds.notifier).mark(thread);
