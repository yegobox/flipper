import 'dart:async';
import 'dart:convert';

import 'package:flipper_design_system/flipper_design_system.dart'
    show CustomAppBar, FlipperMessageTone, FlipperMessenger;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_models/providers/local_inference_engine.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart'
    show onlineShopBranchIdProvider;
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:supabase_models/brick/models/message.model.dart';

import '../providers/conversation_provider.dart';
import '../providers/whatsapp_connection_provider.dart';
import '../providers/whatsapp_message_provider.dart';
import '../providers/flo_unread.dart';
import '../models/flo_models.dart';
import '../claude/claude_cli_runner.dart';
import '../claude/claude_cli_status.dart';
import '../claude/claude_consent.dart';
import '../local/sales_rag_indexer.dart';
import '../models/flo_ai_mode.dart';
import '../services/claude_flo_service.dart';
import '../services/flo_chat_service.dart';
import '../services/local_flo_service.dart';
import '../services/flo_local_briefing_service.dart';
import '../team/flo_team_controller.dart';
import '../team/flo_team_view.dart';
import '../theme/flo_theme.dart';
import '../widgets/conversation_list.dart';
import '../widgets/excel_analysis_modal.dart';
import '../widgets/flo/flo_composer.dart';
import '../widgets/flo/flo_header.dart';
import '../widgets/flo/flo_model_selector.dart';
import '../widgets/flo/flo_home_view.dart';
import '../widgets/flo/flo_inbox_view.dart';
import '../widgets/flo/flo_thread_view.dart';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';

/// Flo — redesigned AI business assistant (Ask Flo + Messages).
class AiScreen extends ConsumerStatefulWidget {
  const AiScreen({super.key, this.onPurchaseCredits, this.chatService});

  final VoidCallback? onPurchaseCredits;

  /// Tests pass a connector stand-in; the app uses the real one.
  @visibleForTesting
  final FloChatService? chatService;

  /// The screen's clock for the briefing day; tests move it past midnight.
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  @override
  ConsumerState<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends ConsumerState<AiScreen>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  late final _chatService = widget.chatService ?? FloChatService();
  final _localFloService = const LocalFloService();
  final _claudeFloService = const ClaudeFloService();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// AI mode. Defaults tier-aware (on-device for free users on capable
  /// devices, cloud otherwise); the user switches via the header selector.
  /// Claude is only ever chosen explicitly, after consent.
  FloAiMode _aiMode = FloAiMode.cloud;
  bool _modeInitialized = false;
  ClaudeCliStatus? _claudeStatus;

  bool get _useLocal => _aiMode == FloAiMode.onDevice;
  bool get _claudeOffered =>
      _claudeStatus != null &&
      _claudeStatus!.state != ClaudeCliState.unavailable;

  bool get _localAvailable => LocalInferenceRegistry.isAvailable;

  String _currentConversationId = '';
  List<Message> _messages = [];
  StreamSubscription<List<Message>>? _messageSub;
  StreamSubscription<FloDailyBriefing?>? _localBriefingSub;
  Timer? _midnight;
  Timer? _remoteFallback;

  /// The briefing day whose server request is running, if any.
  int? _remoteInFlight;
  DateTime? _briefingDate;
  int _briefingGeneration = 0;
  bool _isLoading = false;
  bool _menuOpen = false;
  String? _openCustomer;
  FloPanelMode _mode = FloPanelMode.askFlo;
  List<String> _thinkingSteps = [];
  int? _thinkingActiveIndex;
  String? _attachedFilePath;
  late String _shopName = FlipperL10n.current.aiYourShop;
  String _currency = '';
  FloDailyBriefing? _briefing;
  FloDailyBriefing? _remoteBriefing;
  FloDailyBriefing? _localBriefing;
  bool _briefingLoading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadShopName();
      _subscribeLocalBriefing();
      _scheduleRemoteBriefing();
      _loadDefaultModel();
      _detectClaude();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // A new day schedules its own fetch in _resetDay.
      if (!DateUtils.isSameDay(_briefingDate, AiScreen.clock())) {
        _resetDay();
      } else {
        _loadBriefing();
      }
    }
  }

  /// After the local Ditto briefing has had a moment to arrive, fetch the
  /// server's only if it is still empty.
  void _scheduleRemoteBriefing() {
    _remoteFallback?.cancel();
    _remoteFallback =
        Timer(const Duration(milliseconds: 800), () => _loadBriefing());
  }

  void _resetDay() {
    if (!mounted) return;
    _briefingGeneration++;
    setState(() {
      _briefing = null;
      _remoteBriefing = null;
      _localBriefing = null;
      _briefingLoading = true;
    });
    _subscribeLocalBriefing();
    _scheduleRemoteBriefing();
  }

  void _subscribeLocalBriefing() {
    final now = AiScreen.clock();
    _briefingDate = now;
    _midnight?.cancel();
    _midnight = Timer(
        DateTime(now.year, now.month, now.day + 1).difference(now), _resetDay);
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;
    _localBriefingSub?.cancel();
    _localBriefingSub =
        FloLocalBriefingService.watchToday(branchId).listen((local) {
      if (!mounted) return;
      setState(() {
        _localBriefing = local;
        _briefing = FloLocalBriefingService.merge(_remoteBriefing, local);
        if (local != null) _briefingLoading = false;
      });
    });
  }

  Future<void> _loadBriefing() async {
    if (!mounted) return;
    final generation = _briefingGeneration;
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      if (mounted) setState(() => _briefingLoading = false);
      return;
    }
    // Local Ditto briefing is instant and fresher — skip the heavy remote call
    // when we already have today's numbers (remote was stalling prod for ~60s).
    if (_briefing != null && !(_briefing!.empty)) {
      if (mounted) setState(() => _briefingLoading = false);
      return;
    }
    // One server request per day: a resume while it runs waits for it.
    if (_remoteInFlight == generation) return;
    _remoteInFlight = generation;
    if (mounted) setState(() => _briefingLoading = true);
    FloDailyBriefing? briefing;
    try {
      briefing = await _chatService
          .fetchDailyBriefing(branchId: branchId)
          .timeout(const Duration(seconds: 90));
    } catch (_) {}
    if (_remoteInFlight == generation) _remoteInFlight = null;
    if (!mounted || generation != _briefingGeneration) return;
    setState(() {
      if (briefing != null) {
        _remoteBriefing = briefing;
        _briefing = FloLocalBriefingService.merge(briefing, _localBriefing);
      }
      _briefingLoading = false;
    });
  }

  Future<void> _loadDefaultModel() async {
    if (_modeInitialized) return;
    // Tier-aware default: free users on a capable device get on-device; paid
    // users and unsupported devices get cloud. defaultAiModelProvider already
    // filters local models out where unsupported, so this falls back to cloud.
    var useLocal = false;
    try {
      final model = await ref.read(defaultAiModelProvider.future);
      useLocal = (model?.isLocal ?? false) && _localAvailable;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      // Don't override a mode the user already picked while this loaded.
      if (!_modeInitialized) {
        _aiMode = useLocal ? FloAiMode.onDevice : FloAiMode.cloud;
      }
      _modeInitialized = true;
    });
    _maybeIndexLocalRag();
  }

  Future<void> _detectClaude() async {
    final status = await ClaudeCli.status();
    if (mounted) setState(() => _claudeStatus = status);
  }

  /// Switch modes. Claude needs a ready CLI and a one-time consent, since the
  /// shop figures in the prompt go to Anthropic under the user's account.
  Future<void> _selectMode(FloAiMode mode) async {
    _modeInitialized = true;
    if (mode != FloAiMode.claude) {
      setState(() => _aiMode = mode);
      _maybeIndexLocalRag();
      return;
    }
    final l10n = FlipperL10n.current;
    final status = await ClaudeCli.status(refresh: true);
    if (!mounted) return;
    setState(() => _claudeStatus = status);
    if (status.state == ClaudeCliState.notLoggedIn) {
      _showError(l10n.aiClaudeNotLoggedIn);
      return;
    }
    if (!status.isReady) {
      _showError(l10n.aiClaudeNotInstalled);
      return;
    }
    if (!await ClaudeConsent.isGranted()) {
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.aiClaudeConsentTitle),
          content: Text(l10n.aiClaudeConsentBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.aiClaudeConsentAllow),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await ClaudeConsent.grant();
    }
    if (mounted) setState(() => _aiMode = FloAiMode.claude);
  }

  /// Warm the on-device sales index when local mode is active (background,
  /// best-effort; no-op in cloud mode or on unsupported platforms).
  void _maybeIndexLocalRag() {
    if (!_useLocal || !_localAvailable) return;
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;
    unawaited(SalesRagIndexer.maybeIndex(branchId));
  }

  Future<void> _loadShopName() async {
    try {
      final businessId = ProxyService.box.getBusinessId();
      if (businessId == null) return;
      final business =
          await ProxyService.strategy.getBusiness(businessId: businessId);
      final name = business?.name?.trim();
      final currency = business?.currency?.trim();
      if (mounted) {
        setState(() {
          if (name != null && name.isNotEmpty) _shopName = name;
          if (currency != null && currency.isNotEmpty) _currency = currency;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _remoteFallback?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _messageSub?.cancel();
    _localBriefingSub?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool get _isMobile =>
      MediaQuery.sizeOf(context).width < FloTheme.mobileBreakpoint;

  bool get _showHome =>
      _mode == FloPanelMode.askFlo &&
      _messages.isEmpty &&
      !_isLoading &&
      _currentConversationId.isEmpty;

  Future<void> _newChat() async {
    await _messageSub?.cancel();
    _messageSub = null;
    if (!mounted) return;
    setState(() {
      _currentConversationId = '';
      _messages = [];
      _thinkingSteps = [];
      _thinkingActiveIndex = null;
      _isLoading = false;
      _menuOpen = false;
    });
    _controller.clear();
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _loadBriefing();
    _subscribeLocalBriefing();
  }

  Future<void> _ensureConversation() async {
    if (_currentConversationId.isNotEmpty) return;
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;
    final conversation = await ProxyService.strategy.createConversation(
      title: 'New Conversation',
      branchId: branchId,
      useCase: 'business',
    );
    if (!mounted) return;
    setState(() => _currentConversationId = conversation.id);
    _subscribeToMessages(conversation.id);
  }

  void _subscribeToMessages(String conversationId) {
    _messageSub?.cancel();
    _messageSub = ProxyService.strategy
        .subscribeToMessages(conversationId)
        .listen((msgs) {
      if (!mounted) return;
      setState(() => _messages = msgs);
      _scrollToBottom();
    });
  }

  void _scrollToBottom({bool animated = true, int layoutFrames = 1}) {
    void scroll() {
      if (!_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (animated) {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    }

    void afterFrames(int remaining) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (remaining <= 1) {
          scroll();
        } else {
          afterFrames(remaining - 1);
        }
      });
    }

    afterFrames(layoutFrames);
  }

  Future<void> _sendMessage(String text) async {
    if (text.trim().isEmpty) return;
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      _showError(FlipperL10n.current.aiBranchIdRequired);
      return;
    }
    if (text.startsWith('[file](')) return;

    setState(() {
      _isLoading = true;
      _thinkingSteps = [];
      _thinkingActiveIndex = 0;
    });
    _scrollToBottom();

    try {
      if (_currentConversationId.isEmpty) {
        await _ensureConversation();
      }
      final conversationId = _currentConversationId;

      Message? lastWa;
      for (final m in _messages.reversed) {
        if (m.messageSource == 'whatsapp') {
          lastWa = m;
          break;
        }
      }
      final isWhatsAppReply = lastWa != null;

      await ProxyService.strategy.saveMessage(
        text: text,
        phoneNumber: ProxyService.box.getUserPhone() ?? '',
        branchId: branchId,
        role: 'user',
        conversationId: conversationId,
        messageSource: isWhatsAppReply ? 'whatsapp' : 'ai',
      );
      _controller.clear();

      if (isWhatsAppReply) {
        await _sendWhatsAppReply(text, lastWa, branchId, conversationId);
        return;
      }

      final history = _buildHistory();
      // Resolve the period the question is about (today/yesterday/this week/…)
      // so on-device answers are grounded in the RIGHT window, not just today.
      final period = SalesPeriod.resolve(text);
      final deviceSales =
          await FloLocalBriefingService.deviceSalesContext(branchId, period);
      FloChatResponse? response;
      final steps = <String>[];

      // Route to the on-device model in local mode; otherwise the cloud
      // data-connector. Both yield the same FloChatEvent shape.
      final useLocal = _useLocal && _localAvailable;
      final useClaude = _aiMode == FloAiMode.claude;
      final eventStream = useClaude
          ? _claudeFloService.streamChat(
              message: text,
              history: history,
              deviceSales: deviceSales,
              shopName: _shopName,
              currency: _currency,
            )
          : useLocal
              ? _localFloService.streamChat(
                  branchId: branchId,
                  message: text,
                  history: history,
                  deviceSales: deviceSales,
                  shopName: _shopName,
                  currency: _currency,
                )
              : _chatService.streamChat(
                  branchId: branchId,
                  message: text,
                  history: history,
                  mode: 'business',
                  conversationId: conversationId,
                  deviceSales: deviceSales,
                  shopName: _shopName,
                );

      await for (final event in eventStream) {
        if (event.event == 'thinking') {
          steps.add(event.data);
          if (mounted) {
            setState(() {
              _thinkingSteps = List.from(steps);
              _thinkingActiveIndex = steps.length - 1;
            });
            _scrollToBottom();
          }
        } else if (event.event == 'error') {
          throw FloChatException(event.data);
        } else if (event.event == 'blocks') {
          if (mounted && steps.isNotEmpty) {
            setState(() => _thinkingActiveIndex = steps.length);
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
          final blocks = (jsonDecode(event.data) as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          response = FloChatResponse(
            blocks: blocks,
            modelUsed: '',
            thinking: steps,
          );
        } else if (event.event == 'meta') {
          try {
            final meta = jsonDecode(event.data) as Map<String, dynamic>;
            if (response != null) {
              response = FloChatResponse(
                blocks: response.blocks,
                modelUsed: meta['model_used'] as String? ?? '',
                thinking: (meta['thinking'] as List?)
                        ?.map((e) => e.toString())
                        .toList() ??
                    steps,
              );
            }
          } catch (_) {}
        }
      }

      if (response == null && !useLocal && !useClaude) {
        response = await _chatService.chat(
          branchId: branchId,
          message: text,
          history: history,
          conversationId: conversationId,
          deviceSales: deviceSales,
          shopName: _shopName,
        );
      }
      response ??= FloChatResponse(
        blocks: [
          {
            'type': 'text',
            'html': FlipperL10n.current.aiNoResponse,
          },
        ],
        modelUsed: '',
        thinking: const [],
      );

      final payload = FloMessagePayload(blocks: response.blocks);
      await ProxyService.strategy.saveMessage(
        text: payload.toStorageString(),
        phoneNumber: ProxyService.box.getUserPhone() ?? '',
        branchId: branchId,
        role: 'assistant',
        conversationId: conversationId,
        aiResponse: payload.toStorageString(),
        aiContext: text,
        messageSource: 'ai',
      );

      if (_messages.length <= 2) {
        final title = text.length > 40 ? '${text.substring(0, 40)}…' : text;
        try {
          final convs = ref.read(conversationProvider).value ?? [];
          final conv = convs.firstWhere((c) => c.id == conversationId);
          conv.title = title;
          await ProxyService.strategy.updateConversation(conv);
          ref.invalidate(conversationProvider);
        } catch (_) {}
      }
    } on FloChatException catch (e) {
      _showError(e.message);
    } catch (e) {
      _showError(FlipperL10n.current.errorMessage('$e'));
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _thinkingActiveIndex = null;
        });
        _scrollToBottom(layoutFrames: 2);
      }
    }
  }

  List<Map<String, String>> _buildHistory() {
    final history = <Map<String, String>>[];
    for (final msg in _messages) {
      if (msg.role != 'user' && msg.role != 'assistant') continue;
      var content = msg.text;
      if (FloMessagePayload.isFloMessage(content)) {
        content = FloMessagePayload.tryParse(content)
            .blocks
            .where((b) => b['type'] == 'text')
            .map((b) => b['html']?.toString() ?? '')
            .join('\n');
      }
      history.add({'role': msg.role ?? 'user', 'content': content});
    }
    return history;
  }

  Future<void> _sendWhatsAppReply(
    String text,
    Message lastMessage,
    String branchId,
    String conversationId,
  ) async {
    try {
      // The number and branch the connection was read for: after a branch
      // switch it no longer matches, and the reply must not go out from
      // another branch's number.
      final connection = ref.read(whatsAppConnectionStateProvider).value;
      if (connection == null ||
          !connection.isConnected ||
          connection.branchId != branchId) {
        _showError(FlipperL10n.current.aiWhatsappSendMessageFailed(
            FlipperL10n.current.waReconnectBranch));
        return;
      }
      final client = await ref.read(whatsappBranchOpenerProvider)(branchId);
      try {
        final queued = await client.reply(
          connection.senderPhone,
          lastMessage.phoneNumber,
          text,
          // Quotes the customer's message where the connector supports it.
          replyTo: lastMessage.whatsappMessageId,
        );
        if (queued && mounted) {
          ScaffoldMessenger.of(context).showFlipperMessage(
              context.flipperL10n.waReplyQueued,
              tone: FlipperMessageTone.success);
        }
      } finally {
        client.close();
      }
    } catch (e) {
      _showError(FlipperL10n.current.aiWhatsappSendMessageFailed(
        e is WhatsAppSetupError
            ? whatsAppErrorText(FlipperL10n.current, e)
            : '$e',
      ));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    showCustomSnackBarUtil(context, message, type: NotificationType.error);
  }

  /// The one way into WhatsApp setup from Flo (header, menu, home card,
  /// inbox, phone drawer), so each refreshes the connection after a change.
  /// Not offered in Personal or Local mode (see [whatsAppSetupAvailableProvider]).
  void _openWhatsAppModal() {
    if (!ref.read(whatsAppSetupAvailableProvider)) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => WhatsAppSetupPage(
            branchId: ref.read(onlineShopBranchIdProvider),
            onChanged: () {
              if (!mounted) return;
              ref.invalidate(whatsAppConnectionStateProvider);
              ref.invalidate(whatsappDittoThreadsProvider);
            })));
  }

  void _handleAttach() {
    if (_attachedFilePath != null &&
        (_attachedFilePath!.endsWith('.xlsx') ||
            _attachedFilePath!.endsWith('.xls'))) {
      ExcelAnalysisModal.show(context, _attachedFilePath!);
    }
  }

  /// The Team tab's board in place of the chat when Team is selected.
  Widget _teamOrBody(Widget body) =>
      _mode == FloPanelMode.team ? const Expanded(child: FloTeamView()) : body;

  @override
  Widget build(BuildContext context) {
    final waState = ref.watch(whatsAppConnectionStateProvider);
    final waConnected = waState.value?.isConnected ?? false;
    // Personal and Local mode never offer WhatsApp Business setup.
    final VoidCallback? connectWhatsApp =
        ref.watch(whatsAppSetupAvailableProvider) ? _openWhatsAppModal : null;
    // Pushed on a phone (bottom bar, More): the header has nowhere to put a
    // back button, so wear Flipper's mobile app bar on top of it.
    final withAppBar = _isMobile && (ModalRoute.of(context)?.canPop ?? false);
    final modelSelector = FloModelSelector(
      localAvailable: _localAvailable,
      claudeAvailable: _claudeOffered,
      mode: _aiMode,
      onChanged: _selectMode,
    );
    void toggleMenu() {
      if (_isMobile) {
        _scaffoldKey.currentState?.openDrawer();
      } else {
        setState(() => _menuOpen = !_menuOpen);
      }
    }

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: FloTheme.chatBg,
      drawer: _isMobile
          ? Drawer(
              child: Consumer(
                builder: (context, ref, _) {
                  final conversations =
                      ref.watch(conversationProvider).value ?? [];
                  return ConversationList(
                    conversations: conversations,
                    currentConversationId: _currentConversationId,
                    onConversationSelected: (id) {
                      setState(() => _currentConversationId = id);
                      _subscribeToMessages(id);
                      _scrollToBottom(animated: false);
                      Navigator.pop(context);
                    },
                    onDeleteConversation: (id) async {
                      await ProxyService.strategy.deleteConversation(id);
                      if (_currentConversationId == id) {
                        await _messageSub?.cancel();
                        _messageSub = null;
                        setState(() {
                          _currentConversationId = '';
                          _messages = [];
                        });
                      }
                    },
                    onNewConversation: () {
                      _newChat();
                      Navigator.pop(context);
                    },
                    onConnectWhatsApp: connectWhatsApp == null
                        ? null
                        : () {
                            Navigator.pop(context);
                            connectWhatsApp();
                          },
                  );
                },
              ),
            )
          : null,
      body: SafeArea(
        child: GestureDetector(
          onTap: () {
            if (_menuOpen) setState(() => _menuOpen = false);
          },
          child: Column(
            children: [
              if (withAppBar)
                CustomAppBar(
                  key: const Key('flo-app-bar'),
                  title: 'Flo',
                  icon: Icons.arrow_back,
                  onPop: () => Navigator.of(context).maybePop(),
                  bottomSpacer: 64,
                  isDividerVisible: false,
                  barBackgroundColor: FloTheme.surface,
                  customTrailingWidget: FloHeaderActions(
                    modelSelector:
                        _mode == FloPanelMode.askFlo ? modelSelector : null,
                    onMenuToggle: toggleMenu,
                  ),
                ),
              FloHeader(
                mode: _mode,
                onModeChanged: (m) {
                  setState(() {
                    _mode = m;
                    _openCustomer = null;
                  });
                  if (m == FloPanelMode.askFlo && _showHome) {
                    _loadBriefing();
                  }
                },
                isMobile: _isMobile,
                actionsInAppBar: withAppBar,
                whatsAppConnected: waConnected,
                unreadCount: waConnected
                    ? ref.watch(unreadWhatsAppChatCountProvider)
                    : 0,
                teamUnreadCount: ref.watch(floTeamUnreadProvider),
                modelSelector: modelSelector,
                onNewChat: _newChat,
                onConnectWhatsApp: connectWhatsApp,
                menuOpen: _menuOpen,
                onMenuToggle: toggleMenu,
                menuContent: _menuOpen && !_isMobile
                    ? FloMenuPopover(
                        onNewChat: () {
                          setState(() => _menuOpen = false);
                          _newChat();
                        },
                        onWhatsApp: connectWhatsApp == null
                            ? null
                            : () {
                                setState(() => _menuOpen = false);
                                connectWhatsApp();
                              },
                        whatsAppConnected: waConnected,
                      )
                    : null,
              ),
              _teamOrBody(Expanded(
                child: _mode == FloPanelMode.messages
                    ? FloInboxView(
                        key: ValueKey(waState.value?.phoneNumberId),
                        initialWaId: _openCustomer,
                        connected: waConnected,
                        onConnect: connectWhatsApp,
                        chatService: _chatService,
                      )
                    : _showHome
                        ? SingleChildScrollView(
                            controller: _scrollController,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: FloTheme.contentMaxWidth,
                                ),
                                child: FloHomeView(
                                  shopName: _shopName,
                                  currency:
                                      _currency.isEmpty ? 'RWF' : _currency,
                                  isMobile: _isMobile,
                                  briefing: _briefing,
                                  briefingLoading: _briefingLoading,
                                  onSuggestionTap: _sendMessage,
                                  openCustomer: (id) => setState(() {
                                    _openCustomer = id;
                                    _mode = FloPanelMode.messages;
                                  }),
                                  whatsAppConnected: waConnected,
                                  onConnectWhatsApp: connectWhatsApp,
                                ),
                              ),
                            ),
                          )
                        : FloThreadView(
                            scrollController: _scrollController,
                            messages: _messages,
                            thinkingSteps: _thinkingSteps,
                            thinkingActiveIndex: _thinkingActiveIndex,
                            isLoading: _isLoading,
                            isMobile: _isMobile,
                            onAsk: _sendMessage,
                          ),
              )),
              if (_mode == FloPanelMode.askFlo)
                FloComposer(
                  controller: _controller,
                  enabled: !_isLoading,
                  isMobile: _isMobile,
                  showQuickPrompts: !_showHome && _messages.isNotEmpty,
                  onSend: () => _sendMessage(_controller.text),
                  onAttach: _handleAttach,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
