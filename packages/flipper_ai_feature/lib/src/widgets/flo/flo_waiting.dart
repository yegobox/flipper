import 'package:flipper_design_system/flipper_design_system.dart'
    show
        Corners,
        FlipperFonts,
        FontSizes,
        Insets,
        Sizes,
        bodyStyle,
        captionStyle;
import 'dart:async';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../providers/whatsapp_message_provider.dart';
import '../../theme/flo_theme.dart';
import 'flo_icons.dart';

/// The display stub `groupThreadsFromDocs` adds for a reaction on a message
/// it never stored: outbound, stamped now, but nothing was sent.
bool _isReactionStub(WhatsAppDittoMessage m) =>
    m.outbound &&
    m.phoneNumberId.isEmpty &&
    m.from == 'business' &&
    m.body == '(message)';

/// A read chat can still need a reply. A send from either app closes it;
/// a reaction stub does not, and is left out of the returned chats so each
/// row shows the customer's last message and time.
List<WhatsAppDittoThread> waitingForReply(
    List<WhatsAppDittoThread> threads, DateTime now) {
  final cutoff = now.subtract(const Duration(hours: 24));
  return [
    for (final thread in threads)
      if (thread.messages.where((m) => !_isReactionStub(m)).toList()
          case [..., final last] && final real
          when !last.outbound &&
              !last.imported &&
              last.timestamp.isAfter(cutoff) &&
              !last.timestamp.isAfter(now))
        WhatsAppDittoThread(
            waId: thread.waId, displayName: thread.displayName, messages: real)
  ]..sort((a, b) => a.lastMessageAt.compareTo(b.lastMessageAt));
}

class FloWaiting extends ConsumerStatefulWidget {
  const FloWaiting({super.key, required this.open});
  final ValueChanged<String> open;
  @override
  ConsumerState<FloWaiting> createState() => _FloWaitingState();
}

class _FloWaitingState extends ConsumerState<FloWaiting> {
  Timer? _clock;
  bool _all = false;
  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = waitingForReply(
        ref.watch(whatsappRecentThreadsProvider).value ?? const [],
        DateTime.now());
    if (rows.isEmpty) return const SizedBox.shrink();
    final l = context.flipperL10n;
    return Container(
      margin: EdgeInsets.only(top: Insets.m),
      decoration: BoxDecoration(
          color: FloTheme.surface,
          borderRadius: Corners.s16Border,
          border: Border.all(color: FloTheme.line),
          boxShadow: const [FloTheme.sh1]),
      child: Column(children: [
        Padding(
            padding: EdgeInsets.symmetric(
                horizontal: Insets.m + Insets.sm, vertical: Insets.m),
            child: Row(children: [
              FloIcons.whatsApp(size: Sizes.iconMed, color: FloTheme.waDeep),
              SizedBox(width: Insets.m),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(l.floWaiting,
                        style: bodyStyle.copyWith(
                            fontWeight: FontWeight.w700, color: FloTheme.ink1)),
                    Text(l.floLastDay,
                        style: const TextStyle(
                            fontSize: 12, color: FloTheme.ink2)),
                  ])),
              CircleAvatar(
                  radius: 15,
                  backgroundColor: FloTheme.waTint,
                  child: Text('${rows.length}',
                      style: const TextStyle(
                          color: FloTheme.gainInk,
                          fontWeight: FontWeight.bold,
                          fontSize: 13))),
            ])),
        for (final t in rows.take(_all ? rows.length : 3)) ...[
          const Divider(height: 1, color: FloTheme.lineSoft),
          Material(
              color: Colors.transparent,
              child: ListTile(
                onTap: () => widget.open(t.waId),
                title: Text(t.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: FloTheme.ink1)),
                subtitle: Text(t.lastPreview ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: captionStyle.copyWith(color: FloTheme.ink2)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(DateFormat.Hm().format(t.lastMessageAt.toLocal()),
                      style: FlipperFonts.mono(
                          fontSize: FontSizes.s12, color: FloTheme.ink2)),
                  const SizedBox(width: 12),
                  const Icon(Icons.reply_rounded,
                      color: FloTheme.blue, size: 21),
                ]),
              )),
        ],
        if (rows.length > 3)
          TextButton(
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? l.saleItemsShowLess : l.viewAll)),
      ]),
    );
  }
}
