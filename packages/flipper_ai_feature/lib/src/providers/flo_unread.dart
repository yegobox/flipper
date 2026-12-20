import 'dart:async';

import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../team/flo_team_controller.dart';
import 'whatsapp_connection_provider.dart';
import 'whatsapp_message_provider.dart';

final floHasUnreadProvider = Provider.autoDispose<bool>((ref) {
  final team = ref.watch(floTeamUnreadProvider);
  final chats = ref.watch(unreadWhatsAppChatsProvider);
  return team > 0 || chats.isNotEmpty;
});

final _prefs =
    FutureProvider.autoDispose((ref) => SharedPreferences.getInstance());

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
    final prefs = ref.watch(_prefs).value;
    if (prefs == null) return null;
    return {...?prefs.getStringList(key)};
  }

  void mark(WhatsAppDittoThread thread) {
    final key = ref.read(inboxReadKeyProvider);
    final seen = state;
    if (key == null || seen == null) return;
    final ids = {...seen, ..._incoming(thread)};
    if (ids.length == seen.length) return;
    // The connector returns up to 1000 rows. Retain read IDs still in view
    // even when old chats are opened after newer ones.
    if (ids.length > 2000) {
      final threads = ref.read(whatsappDittoThreadsProvider).value;
      if (threads != null) ids.retainAll(threads.expand(_incoming));
    }
    state = ids;
    unawaited(ref
        .read(_prefs)
        .requireValue
        .setStringList(key, ids.toList())
        .catchError((_) => false));
  }
}

Iterable<String> _incoming(WhatsAppDittoThread thread) => thread.messages
    .where((m) => !m.outbound && !m.imported && m.id.isNotEmpty)
    .map((m) => m.id);

final _readIds =
    NotifierProvider.autoDispose<_ReadIds, Set<String>?>(_ReadIds.new);

final unreadWhatsAppChatsProvider = Provider.autoDispose<Set<String>>((ref) {
  final threads = ref.watch(whatsappDittoThreadsProvider).value;
  if (threads == null || threads.isEmpty) return const {};
  final seen = ref.watch(_readIds);
  if (seen == null) return const {};
  return {
    for (final thread in threads)
      if (_incoming(thread).any((id) => !seen.contains(id))) thread.waId,
  };
});

void markWhatsAppRead(WidgetRef ref, WhatsAppDittoThread thread) =>
    ref.read(_readIds.notifier).mark(thread);
