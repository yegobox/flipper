import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart'
    show whatsAppErrorText;
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:http/http.dart' as http;

import '../../providers/whatsapp_connection_provider.dart';
import '../../services/whatsapp_connection_service.dart'
    show WhatsAppConnectionState;
import '../../providers/whatsapp_message_provider.dart';
import '../../providers/flo_unread.dart';
import '../../services/flo_chat_service.dart';
import '../../theme/flo_theme.dart';
import 'flo_icons.dart';
import 'flo_mark.dart';

/// WhatsApp Messages inbox — reads the connected branch through the connector.
class FloInboxView extends ConsumerStatefulWidget {
  const FloInboxView({
    super.key,
    required this.connected,
    this.initialWaId,
    required this.onConnect,
    required this.chatService,
  });

  final bool connected;
  final String? initialWaId;

  /// Null where WhatsApp setup is not offered (Personal or Local mode).
  final VoidCallback? onConnect;
  final FloChatService chatService;

  @override
  ConsumerState<FloInboxView> createState() => _FloInboxViewState();
}

class _FloInboxViewState extends ConsumerState<FloInboxView> {
  late String? _selectedWaId = widget.initialWaId;

  /// A chat opened from the waiting list gets the AI draft a tap in the list
  /// loads, once, when its thread first arrives.
  late bool _initialDraft = widget.initialWaId != null;
  final _search = TextEditingController();
  int _draftRequest = 0;
  String? _draftText;
  final _replyController = TextEditingController();
  bool _draftLoading = false;
  bool _sending = false;

  @override
  void dispose() {
    _search.dispose();
    _replyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.connected) {
      return _LockedState(onConnect: widget.onConnect);
    }

    final unread = ref.watch(unreadWhatsAppChatsProvider);
    final threadsAsync = ref.watch(whatsappDittoThreadsProvider);
    return LayoutBuilder(builder: (context, constraints) {
      final isMobile = constraints.maxWidth < FloTheme.mobileBreakpoint;

      return threadsAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation(FloTheme.blue),
          ),
        ),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: FloTheme.loss, size: 32),
                const SizedBox(height: 12),
                Text(
                  context.flipperL10n.aiWhatsappReadInboxFailed(
                    whatsAppErrorText(context.flipperL10n, e),
                  ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: FloTheme.ink2, fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => ref.invalidate(whatsappDittoThreadsProvider),
                  child: Text(context.flipperL10n.retry),
                ),
              ],
            ),
          ),
        ),
        data: (threads) {
          final selected = _selectedWaId == null
              ? null
              : threads.cast<WhatsAppDittoThread?>().firstWhere(
                    (t) => t?.waId == _selectedWaId,
                    orElse: () => null,
                  );

          if (_initialDraft && selected != null) {
            _initialDraft = false;
            if (selected.waId == widget.initialWaId) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _selectedWaId == selected.waId) {
                  _loadDraft(selected);
                }
              });
            }
          }
          if (selected != null && unread.contains(selected.waId)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted ||
                  _selectedWaId != selected.waId ||
                  !TickerMode.valuesOf(context).enabled ||
                  ModalRoute.isCurrentOf(context) == false) return;
              final current = ref.read(whatsappDittoThreadsProvider).value;
              if (current != null && current.contains(selected))
                markWhatsAppRead(ref, selected);
            });
          }
          if (isMobile && selected != null) {
            return _ThreadPane(
              thread: selected,
              draftText: _draftText,
              draftLoading: _draftLoading,
              sending: _sending,
              replyController: _replyController,
              onBack: () => setState(() => _selectedWaId = null),
              onSend: () => _sendReply(selected),
              onDraft: () => _loadDraft(selected),
            );
          }

          return Row(
            children: [
              SizedBox(
                width: isMobile ? constraints.maxWidth : 340,
                // Ages the "now" / "5m" labels while the inbox is quiet: an
                // unchanged poll yields nothing, so nothing else rebuilds it.
                child: _Ticker(
                  every: const Duration(seconds: 30),
                  builder: (_) => _ListPane(
                    threads: threads,
                    unread: unread,
                    search: _search,
                    onRefresh: () =>
                        ref.invalidate(whatsappDittoThreadsProvider),
                    selectedWaId: _selectedWaId,
                    onSelect: (waId) {
                      if (_selectedWaId == waId) return;
                      _replyController.clear();
                      setState(() {
                        _selectedWaId = waId;
                        _draftText = null;
                      });
                      final t =
                          threads.where((x) => x.waId == waId).firstOrNull;
                      if (t != null) _loadDraft(t);
                    },
                  ),
                ),
              ),
              if (!isMobile) ...[
                const VerticalDivider(width: 1, color: FloTheme.line),
                Expanded(
                  child: selected == null
                      ? const _EmptyThreadHint()
                      : _ThreadPane(
                          thread: selected,
                          draftText: _draftText,
                          draftLoading: _draftLoading,
                          sending: _sending,
                          replyController: _replyController,
                          onBack: null,
                          onSend: () => _sendReply(selected),
                          onDraft: () => _loadDraft(selected),
                        ),
                ),
              ],
            ],
          );
        },
      );
    });
  }

  Future<void> _loadDraft(WhatsAppDittoThread thread) async {
    final request = ++_draftRequest;
    final original = _replyController.text;
    setState(() => _draftLoading = true);
    try {
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) return;
      final inbound =
          thread.messages.reversed.cast<WhatsAppDittoMessage?>().firstWhere(
                (m) => m != null && !m.outbound,
                orElse: () => null,
              );
      if (inbound == null) return;
      final draft = await widget.chatService.requestDraft(
        branchId: branchId,
        customerMessage: inbound.body,
      );
      if (mounted &&
          request == _draftRequest &&
          _selectedWaId == thread.waId &&
          original == _replyController.text) {
        setState(() => _draftText = draft.draft);
        _replyController.text = draft.draft;
      }
    } catch (_) {
    } finally {
      if (mounted && request == _draftRequest)
        setState(() => _draftLoading = false);
    }
  }

  Future<void> _sendReply(WhatsAppDittoThread thread) async {
    final text = _replyController.text.trim();
    if (text.isEmpty || _sending) return;
    final businessId = ProxyService.box.getBusinessId();
    if (businessId == null) return;

    // The number and branch that scoped this inbox, never the thread's last
    // message: a reaction to a message not loaded yet is a synthetic row with
    // no phone number.
    final connection = ref.read(whatsAppConnectionStateProvider).value;
    final phone = connection?.phoneNumberId;
    setState(() => _sending = true);
    try {
      if (connection == null ||
          !connection.isConnected ||
          phone == null ||
          phone.isEmpty) {
        throw const WhatsAppSetupError(WhatsAppSetupErrorCode.noBranch);
      }
      final client =
          await ref.read(whatsappBranchOpenerProvider)(connection.branchId);
      try {
        final queued =
            await client.reply(connection.senderPhone, thread.waId, text);
        if (!mounted) return;
        if (queued) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.flipperL10n.waReplyQueued)),
          );
        }
        ref.invalidate(whatsappDittoThreadsProvider);
      } finally {
        client.close();
      }
      if (_selectedWaId != thread.waId || _replyController.text.trim() != text)
        return;
      _replyController.clear();
      setState(() => _draftText = null);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.flipperL10n.aiWhatsappSendFailed(
                e is WhatsAppSetupError
                    ? whatsAppErrorText(context.flipperL10n, e)
                    : '$e',
              ),
            ),
            backgroundColor: FloTheme.loss,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }
}

class _LockedState extends StatelessWidget {
  const _LockedState({required this.onConnect});
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: FloTheme.blueTint,
                borderRadius: BorderRadius.circular(14),
              ),
              child: FloIcons.whatsApp(size: 28, color: FloTheme.blueDeep),
            ),
            const SizedBox(height: 16),
            Text(
              context.flipperL10n.aiWhatsappAnswerCustomers,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: FloTheme.ink1,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.flipperL10n.aiWhatsappConnectPitch,
              textAlign: TextAlign.center,
              style: const TextStyle(color: FloTheme.ink2),
            ),
            if (onConnect != null) ...[
              const SizedBox(height: 20),
              SizedBox(
                height: 44,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: FloTheme.gradBtn,
                      borderRadius: BorderRadius.circular(FloTheme.radiusMd),
                      boxShadow: const [FloTheme.shBlue],
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: onConnect,
                        borderRadius: BorderRadius.circular(FloTheme.radiusMd),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FloIcons.link(size: 16, color: Colors.white),
                              const SizedBox(width: 8),
                              Text(
                                context.flipperL10n.aiWhatsappConnect,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Rebuilds [builder] every [every] while mounted, and nothing else.
class _Ticker extends StatefulWidget {
  const _Ticker({required this.every, required this.builder});
  final Duration every;
  final WidgetBuilder builder;

  @override
  State<_Ticker> createState() => _TickerState();
}

class _TickerState extends State<_Ticker> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.every, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class _EmptyThreadHint extends StatelessWidget {
  const _EmptyThreadHint();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: FloTheme.surface2,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: FloTheme.line),
            ),
            child: FloIcons.whatsApp(size: 24, color: FloTheme.ink3),
          ),
          const SizedBox(height: 14),
          Text(
            context.flipperL10n.aiWhatsappSelectCustomer,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: FloTheme.ink1,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            context.flipperL10n.aiWhatsappInboxSource,
            style: const TextStyle(fontSize: 13, color: FloTheme.ink3),
          ),
        ],
      ),
    );
  }
}

class _ListPane extends StatelessWidget {
  const _ListPane({
    required this.threads,
    required this.unread,
    required this.search,
    required this.onRefresh,
    required this.selectedWaId,
    required this.onSelect,
  });

  final List<WhatsAppDittoThread> threads;
  final Set<String> unread;
  final TextEditingController search;
  final VoidCallback onRefresh;
  final String? selectedWaId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: search,
      builder: (context, value, _) {
        final q = value.text.trim().toLowerCase();
        // Match the number only for phone-shaped queries ("+250 788"), so
        // "order 250" does not pull in every Rwandan contact.
        final phoneShaped = RegExp(r'^[+0-9\s().-]+$').hasMatch(q);
        final digits = phoneShaped ? q.replaceAll(RegExp(r'[^0-9]'), '') : '';
        final visible = q.isEmpty
            ? threads
            : threads
                .where((t) =>
                    t.displayName.toLowerCase().contains(q) ||
                    (digits.isNotEmpty && t.waId.contains(digits)) ||
                    t.messages.any((m) => m.body.toLowerCase().contains(q)))
                .toList();
        return _content(context, visible);
      },
    );
  }

  Widget _content(BuildContext context, List<WhatsAppDittoThread> threads) {
    return ColoredBox(
      color: FloTheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 4, 4),
            child: Row(
              children: [
                FloIcons.whatsApp(size: 16, color: FloTheme.blueDeep),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.flipperL10n.aiWhatsappCustomers,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.01,
                      color: FloTheme.ink1,
                    ),
                  ),
                ),
                Text(
                  '${threads.length}',
                  style: FloTheme.mono(12).copyWith(color: FloTheme.ink3),
                ),
                IconButton(
                    onPressed: onRefresh,
                    tooltip: context.flipperL10n.refresh,
                    icon: const Icon(Icons.refresh, size: 19)),
              ],
            ),
          ),
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: TextField(
                controller: search,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: FloTheme.blueTint,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none),
                  prefixIcon: const Icon(Icons.search, size: 20),
                  hintText: MaterialLocalizations.of(context).searchFieldLabel,
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          onPressed: search.clear,
                          icon: const Icon(Icons.close, size: 18)),
                ),
              )),
          const Divider(height: 1, color: FloTheme.line),
          Expanded(
            child: threads.isEmpty && search.text.isNotEmpty
                ? Center(child: Text(context.flipperL10n.customersNoneFound))
                : threads.isEmpty
                    ? const _EmptyCustomerList()
                    : ListView.separated(
                        itemCount: threads.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, color: FloTheme.lineSoft),
                        itemBuilder: (context, i) {
                          final t = threads[i];
                          final selected = t.waId == selectedWaId;
                          return Material(
                            color:
                                selected ? FloTheme.blueTint : FloTheme.surface,
                            child: InkWell(
                              onTap: () => onSelect(t.waId),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    Badge(
                                        isLabelVisible: unread.contains(t.waId),
                                        smallSize: 9,
                                        child: _Avatar(label: t.displayName)),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            t.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: FloTheme.ink1,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            t.lastPreview ?? t.waId,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: FloTheme.ink3,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      _relativeTime(t.lastMessageAt),
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: FloTheme.ink4,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  static String _relativeTime(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.inMinutes < 1) return FlipperL10n.current.floTimeNow;
    if (diff.inHours < 1) {
      return FlipperL10n.current.floTimeMinutesShort('${diff.inMinutes}');
    }
    if (diff.inDays < 1) {
      final h = local.hour.toString().padLeft(2, '0');
      final m = local.minute.toString().padLeft(2, '0');
      return '$h:$m';
    }
    if (diff.inDays < 7) {
      return FlipperL10n.current.floTimeDaysShort('${diff.inDays}');
    }
    return '${local.day}/${local.month}';
  }
}

class _EmptyCustomerList extends StatelessWidget {
  const _EmptyCustomerList();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.chat_bubble_outline_rounded,
                size: 36, color: FloTheme.ink4),
            const SizedBox(height: 12),
            Text(
              context.flipperL10n.aiWhatsappNoMessages,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: FloTheme.ink1,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              context.flipperL10n.aiWhatsappNoMessagesHint,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 12.5, height: 1.4, color: FloTheme.ink3),
            ),
          ],
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final initial = label.isNotEmpty ? label[0].toUpperCase() : '?';
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: FloTheme.blueTint,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: FloTheme.blueTint2),
      ),
      child: Text(
        initial,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: FloTheme.blueDeep,
        ),
      ),
    );
  }
}

class _ThreadPane extends StatefulWidget {
  const _ThreadPane({
    required this.thread,
    required this.draftText,
    required this.draftLoading,
    required this.sending,
    required this.replyController,
    this.onBack,
    required this.onSend,
    required this.onDraft,
  });

  final WhatsAppDittoThread thread;
  final String? draftText;
  final bool draftLoading;
  final bool sending;
  final TextEditingController replyController;
  final VoidCallback? onBack;
  final VoidCallback onSend;
  final VoidCallback onDraft;

  @override
  State<_ThreadPane> createState() => _ThreadPaneState();
}

class _ThreadPaneState extends State<_ThreadPane> {
  final _scroll = ScrollController();
  String? _trackedWaId;
  String? _lastMessageId;
  int _lastMessageCount = 0;

  @override
  void initState() {
    super.initState();
    _trackedWaId = widget.thread.waId;
    _syncMessageCursor(forceScroll: true);
  }

  @override
  void didUpdateWidget(covariant _ThreadPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.thread.waId != _trackedWaId) {
      _trackedWaId = widget.thread.waId;
      _lastMessageId = null;
      _lastMessageCount = 0;
      _syncMessageCursor(forceScroll: true);
      return;
    }
    _syncMessageCursor(forceScroll: false);
  }

  void _syncMessageCursor({required bool forceScroll}) {
    final msgs = widget.thread.messages;
    final lastId = msgs.isEmpty ? null : msgs.last.id;
    final grew = msgs.length > _lastMessageCount || lastId != _lastMessageId;
    _lastMessageCount = msgs.length;
    _lastMessageId = lastId;
    if (forceScroll || grew) {
      _scrollToLatest(animate: !forceScroll);
    }
  }

  void _scrollToLatest({required bool animate}) {
    void jump() {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      if (animate) {
        _scroll.animateTo(
          max,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(max);
      }
    }

    // Layout may need two frames after the list grows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      jump();
      WidgetsBinding.instance.addPostFrameCallback((_) => jump());
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final thread = widget.thread;
    return ColoredBox(
      color: FloTheme.chatBg,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: const BoxDecoration(
              color: FloTheme.surface,
              border: Border(bottom: BorderSide(color: FloTheme.line)),
            ),
            child: Row(
              children: [
                if (widget.onBack != null)
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: widget.onBack,
                    color: FloTheme.ink2,
                  ),
                _Avatar(label: thread.displayName),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        thread.displayName,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: FloTheme.ink1,
                        ),
                      ),
                      Text(
                        thread.waId,
                        style:
                            FloTheme.mono(11.5).copyWith(color: FloTheme.ink3),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: FloTheme.blueTint,
                    borderRadius: BorderRadius.circular(FloTheme.radiusPill),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FloIcons.whatsApp(size: 12, color: FloTheme.blueDeep),
                      const SizedBox(width: 4),
                      Text(
                        '${thread.messages.length}',
                        style: FloTheme.mono(11).copyWith(
                          fontWeight: FontWeight.w700,
                          color: FloTheme.blueDeep,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: thread.messages.isEmpty
                ? Center(
                    child: Text(
                      context.flipperL10n.aiWhatsappNoThreadMessages,
                      style: const TextStyle(color: FloTheme.ink3),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    itemCount: thread.messages.length,
                    itemBuilder: (context, i) {
                      final m = thread.messages[i];
                      return _Bubble(message: m);
                    },
                  ),
          ),
          if (widget.draftText != null && widget.draftText!.isNotEmpty)
            _DraftCard(
              draft: widget.draftText!,
              replyController: widget.replyController,
              onSend: widget.onSend,
            ),
          _ComposerBar(
            replyController: widget.replyController,
            draftLoading: widget.draftLoading,
            sending: widget.sending,
            onDraft: widget.onDraft,
            onSend: widget.onSend,
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});
  final WhatsAppDittoMessage message;

  @override
  Widget build(BuildContext context) {
    final fromUs = message.outbound;
    final reactions = message.reactions;
    final onBlue = fromUs;
    return Align(
      alignment: fromUs ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.72,
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: reactions.isEmpty ? 10 : 4),
          child: Column(
            crossAxisAlignment:
                fromUs ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: fromUs ? FloTheme.blue : FloTheme.surface,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(16),
                    topRight: const Radius.circular(16),
                    bottomLeft: Radius.circular(fromUs ? 16 : 4),
                    bottomRight: Radius.circular(fromUs ? 4 : 16),
                  ),
                  border: fromUs ? null : Border.all(color: FloTheme.line),
                  boxShadow: const [FloTheme.sh1],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.isDocument) ...[
                      _PdfAttachment(message: message, onBlue: onBlue),
                      if (_captionForDocument(message) != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _captionForDocument(message)!,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.4,
                            color: onBlue ? Colors.white : FloTheme.ink1,
                          ),
                        ),
                      ],
                    ] else
                      Text(
                        message.body,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: onBlue ? Colors.white : FloTheme.ink1,
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      _formatTime(message.timestamp),
                      style: TextStyle(
                        fontSize: 10.5,
                        color: onBlue
                            ? Colors.white.withValues(alpha: 0.75)
                            : FloTheme.ink4,
                      ),
                    ),
                  ],
                ),
              ),
              if (reactions.isNotEmpty)
                Transform.translate(
                  offset: const Offset(0, -6),
                  child: _ReactionChips(
                    reactions: reactions,
                    alignEnd: fromUs,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String? _captionForDocument(WhatsAppDittoMessage m) {
    final body = m.body.trim();
    if (body.isEmpty) return null;
    final name = m.displayFilename;
    if (body == name || body == '[${m.messageType}]') return null;
    if (body.toLowerCase() == 'document') return null;
    return body;
  }

  static String _formatTime(DateTime t) {
    final local = t.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

class _PdfAttachment extends ConsumerStatefulWidget {
  const _PdfAttachment({
    required this.message,
    required this.onBlue,
  });

  final WhatsAppDittoMessage message;
  final bool onBlue;

  @override
  ConsumerState<_PdfAttachment> createState() => _PdfAttachmentState();
}

class _PdfAttachmentState extends ConsumerState<_PdfAttachment> {
  bool _busy = false;

  Future<void> _download() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await _loadPdfBytes(
        widget.message,
        // Read only when the bytes are not on the message already.
        () => _fetchFromConnector(
          widget.message,
          ref.read(whatsAppConnectionStateProvider).value,
          ref.read(whatsappBranchOpenerProvider),
        ),
      );
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.flipperL10n.aiWhatsappPdfDownloadFailed),
            backgroundColor: FloTheme.loss,
          ),
        );
        return;
      }

      final fileName = widget.message.displayFilename.endsWith('.pdf')
          ? widget.message.displayFilename
          : '${widget.message.displayFilename}.pdf';

      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: context.flipperL10n.aiWhatsappSavePdf,
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        bytes: bytes,
      );
      if (!mounted) return;
      if (savedPath == null) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.flipperL10n.aiWhatsappSavedFile(fileName)),
          backgroundColor: FloTheme.blueDeep,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.flipperL10n.aiWhatsappDownloadFailed('$e')),
          backgroundColor: FloTheme.loss,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onBlue = widget.onBlue;
    final name = widget.message.displayFilename;
    final canDownload = widget.message.hasDownloadableMedia;

    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color:
              onBlue ? Colors.white.withValues(alpha: 0.14) : FloTheme.blueTint,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color:
                onBlue ? Colors.white.withValues(alpha: 0.22) : FloTheme.line,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: canDownload && !_busy ? _download : null,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: onBlue
                          ? Colors.white.withValues(alpha: 0.18)
                          : FloTheme.surface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.picture_as_pdf_rounded,
                      size: 22,
                      color: onBlue ? Colors.white : FloTheme.loss,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: onBlue ? Colors.white : FloTheme.ink1,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.flipperL10n.aiWhatsappPdfDocument,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: onBlue
                                ? Colors.white.withValues(alpha: 0.75)
                                : FloTheme.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_busy)
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: onBlue ? Colors.white : FloTheme.blue,
                      ),
                    )
                  else
                    Icon(
                      Icons.download_rounded,
                      size: 20,
                      color: onBlue
                          ? Colors.white.withValues(alpha: 0.9)
                          : FloTheme.blueDeep,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The attachment's bytes, or null when they cannot be had (offline, an older
/// connector, a timeout, Local mode). Never throws, so the caller's
/// "download failed" path is the only failure path.
Future<Uint8List?> _loadPdfBytes(
  WhatsAppDittoMessage message,
  Future<Uint8List?> Function() fromConnector,
) async {
  final embedded = message.mediaBase64?.trim();
  if (embedded != null && embedded.isNotEmpty) {
    try {
      return Uint8List.fromList(base64Decode(embedded));
    } catch (_) {}
  }

  final direct = message.mediaUrl?.trim();
  if (direct != null && direct.isNotEmpty) {
    try {
      final response = await http
          .get(Uri.parse(direct))
          .timeout(WhatsAppBranchClient.timeout);
      if (response.statusCode >= 200 && response.statusCode < 400) {
        return response.bodyBytes;
      }
    } catch (_) {}
  }

  try {
    return await fromConnector();
  } catch (_) {
    return null;
  }
}

/// Through the branch's connector, for the number that scoped the inbox.
Future<Uint8List?> _fetchFromConnector(
  WhatsAppDittoMessage message,
  WhatsAppConnectionState? connection,
  Future<WhatsAppBranchClient> Function(String branchId) open,
) async {
  if (connection == null || !connection.isConnected) return null;
  WhatsAppBranchClient? client;
  try {
    client = await open(connection.branchId);
    return await client.inboundMedia(
      phone: connection.senderPhone,
      messageId: message.id,
      mediaId: message.mediaId,
    );
  } catch (_) {
    return null;
  } finally {
    client?.close();
  }
}

class _ReactionChips extends StatelessWidget {
  const _ReactionChips({
    required this.reactions,
    required this.alignEnd,
  });

  final List<WhatsAppReaction> reactions;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    // Collapse duplicate emojis with counts (WhatsApp-style).
    final counts = <String, int>{};
    for (final r in reactions) {
      counts.update(r.emoji, (v) => v + 1, ifAbsent: () => 1);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Wrap(
        alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final e in counts.entries)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: FloTheme.surface,
                borderRadius: BorderRadius.circular(FloTheme.radiusPill),
                border: Border.all(color: FloTheme.line),
                boxShadow: const [FloTheme.sh1],
              ),
              child: Text(
                e.value > 1 ? '${e.key} ${e.value}' : e.key,
                style: const TextStyle(fontSize: 13, height: 1.1),
              ),
            ),
        ],
      ),
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.draft,
    required this.replyController,
    required this.onSend,
  });

  final String draft;
  final TextEditingController replyController;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: FloTheme.surface,
        borderRadius: BorderRadius.circular(FloTheme.radiusMd),
        border: Border.all(color: FloTheme.blueTint2),
        boxShadow: const [FloTheme.sh1],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const FloMark(size: 18),
              const SizedBox(width: 8),
              Text(
                context.flipperL10n.aiWhatsappFloSuggestedReply,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: FloTheme.ink1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            draft,
            style: const TextStyle(
              fontSize: 13.5,
              height: 1.4,
              color: FloTheme.ink2,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton(
                onPressed: () {
                  replyController.text = draft;
                  onSend();
                },
                child: Text(context.flipperL10n.aiWhatsappSend),
              ),
              TextButton(
                onPressed: () => replyController.text = draft,
                child: Text(context.flipperL10n.aiWhatsappEditFirst),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ComposerBar extends StatelessWidget {
  const _ComposerBar({
    required this.replyController,
    required this.draftLoading,
    required this.sending,
    required this.onDraft,
    required this.onSend,
  });

  final TextEditingController replyController;
  final bool draftLoading;
  final bool sending;
  final VoidCallback onDraft;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
      decoration: const BoxDecoration(
        color: FloTheme.surface,
        border: Border(top: BorderSide(color: FloTheme.line)),
      ),
      child: Row(
        children: [
          TextButton(
            onPressed: draftLoading ? null : onDraft,
            style: TextButton.styleFrom(
              foregroundColor: FloTheme.blueDeep,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            child: draftLoading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.flipperL10n.aiWhatsappDraft),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: replyController,
              minLines: 1,
              maxLines: 4,
              enabled: !sending,
              decoration: InputDecoration(
                hintText: context.flipperL10n.aiWhatsappReplyHint,
                hintStyle: const TextStyle(color: FloTheme.ink4),
                filled: true,
                fillColor: FloTheme.surface2,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(FloTheme.radiusMd),
                  borderSide: const BorderSide(color: FloTheme.line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(FloTheme.radiusMd),
                  borderSide: const BorderSide(color: FloTheme.line),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(FloTheme.radiusMd),
                  borderSide:
                      const BorderSide(color: FloTheme.blue, width: 1.5),
                ),
              ),
              onSubmitted: (_) => onSend(),
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: Colors.transparent,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                gradient: FloTheme.gradBtn,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [FloTheme.shBlue],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: sending ? null : onSend,
                  borderRadius: BorderRadius.circular(12),
                  child: Center(
                    child: sending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(Colors.white),
                            ),
                          )
                        : FloIcons.send(size: 18, color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
