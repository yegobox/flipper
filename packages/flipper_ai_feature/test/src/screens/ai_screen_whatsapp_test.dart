import 'dart:async';
import 'dart:convert';

import 'package:flipper_ai_feature/src/models/flo_models.dart';
import 'package:flipper_ai_feature/src/providers/conversation_provider.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_connection_provider.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/screens/ai_screen.dart';
import 'package:flipper_ai_feature/src/services/flo_chat_service.dart';
import 'package:flipper_ai_feature/src/services/whatsapp_connection_service.dart';
import 'package:flipper_ai_feature/src/team/flo_team_controller.dart';
import 'package:flipper_ai_feature/src/widgets/conversation_list.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_composer.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_header.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_inbox_view.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_sales_day.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_waiting.dart';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperTheme;
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart'
    show onlineShopBranchIdProvider;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/local_inference_engine.dart';
import 'package:flipper_models/sync/capella/capella_sync.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_models/brick/models/all_models.dart' as models;
import 'package:supabase_models/brick/models/conversation.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../helpers/mocks.dart';
import '../team/fake_flo_team_repository.dart';

class _MockCapella extends Mock implements CapellaSync {}

/// The connector's briefing and draft endpoints, answered by the test.
class _Connector extends FloChatService {
  final briefings = <Completer<FloDailyBriefing>>[];
  final drafts = <String>[];

  @override
  Future<FloDailyBriefing> fetchDailyBriefing({required String branchId}) {
    final answer = Completer<FloDailyBriefing>();
    briefings.add(answer);
    return answer.future;
  }

  @override
  Future<FloWhatsAppDraft> requestDraft({
    required String branchId,
    required String customerMessage,
    String? threadContext,
  }) async {
    drafts.add(customerMessage);
    return const FloWhatsAppDraft(src: 'MiniData', draft: 'Yes, we deliver.');
  }
}

/// A server briefing for [revenue] (English wire values).
FloDailyBriefing _serverBriefing(String revenue) => FloDailyBriefing.fromJson({
      'date_label': '22 Dec',
      'headline': 'Sales are coming in today.',
      'body_html': 'Revenue reached <b>RWF $revenue</b> across '
          '<b>12 transactions</b> so far today.',
      'stats': [
        {'label': 'Revenue', 'unit': 'RWF', 'value': revenue},
        {'label': 'Units sold', 'value': '30'},
      ],
    });

class _FixedConnection
    extends StateNotifier<AsyncValue<WhatsAppConnectionState>>
    implements WhatsAppConnectionNotifier {
  _FixedConnection(WhatsAppConnectionState state)
      : super(AsyncValue.data(state));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The customer's message the next Flo reply answers.
final _waMessage = models.Message(
  text: 'Do you deliver?',
  role: 'user',
  conversationId: 'conv-1',
  branchId: '1',
  phoneNumber: '250788000001',
  delivered: true,
  messageSource: 'whatsapp',
  whatsappMessageId: 'wamid-1',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setupPathProviderMock();

  // Only mocks go into the locator, as in ai_screen_claude_test.dart.
  final strategy = MockSyncStrategy();
  final db = MockDatabaseSync();
  final box = MockBox();
  String? branchId;
  final requests = <http.Request>[];

  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  void put<T extends Object>(T value, {String? name}) {
    if (getIt.isRegistered<T>(instanceName: name)) {
      getIt.unregister<T>(instanceName: name);
    }
    getIt.registerSingleton<T>(value, instanceName: name);
  }

  setUpAll(() {
    registerFallbackValue(
      Conversation(id: 'f', title: 'f', branchId: '', createdAt: DateTime(0)),
    );
    put<SyncStrategy>(strategy, name: 'strategy');
    put<LocalStorage>(box);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests.clear();
    when(() => strategy.current).thenReturn(db);
    branchId = null;
    when(() => box.getBranchId()).thenAnswer((_) => branchId);
    when(() => box.getBusinessId()).thenReturn(null);
    when(() => box.getUserPhone()).thenReturn('250788000000');

    final capella = _MockCapella();
    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(capella);
    when(
      () => capella.transactionsStream(
        startDate: any(named: 'startDate'),
        endDate: any(named: 'endDate'),
        branchId: any(named: 'branchId'),
        skipOriginalTransactionCheck: any(
          named: 'skipOriginalTransactionCheck',
        ),
        removeAdjustmentTransactions: any(
          named: 'removeAdjustmentTransactions',
        ),
        forceRealData: any(named: 'forceRealData'),
      ),
    ).thenAnswer((_) => Stream.value(<models.ITransaction>[]));

    when(
      () => db.subscribeToMessages(any()),
    ).thenAnswer((_) => Stream.value([_waMessage]));
    when(
      () => db.saveMessage(
        text: any(named: 'text'),
        phoneNumber: any(named: 'phoneNumber'),
        branchId: any(named: 'branchId'),
        role: any(named: 'role'),
        conversationId: any(named: 'conversationId'),
        aiResponse: any(named: 'aiResponse'),
        aiContext: any(named: 'aiContext'),
        messageSource: any(named: 'messageSource'),
      ),
    ).thenAnswer((_) async => _waMessage);
  });

  /// A connector that answers every request with [reply].
  Future<WhatsAppBranchClient> Function(String) connector(
    http.Response Function() reply,
  ) =>
      (branch) async => WhatsAppBranchClient(
            branch: branch,
            base: 'https://connector.example/',
            client: MockClient((request) async {
              requests.add(request);
              return reply();
            }),
          );

  Future<void> pumpScreen(
    WidgetTester tester, {
    Size size = const Size(2560, 1440),
    bool setupAvailable = true,
    WhatsAppConnectionState connection = const WhatsAppConnectionState(),
    Future<WhatsAppBranchClient> Function(String)? open,
    VoidCallback? onInboxOpen,
    VoidCallback? onInboxClose,
    FloChatService? chatService,
    List<WhatsAppDittoThread> threads = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          floTeamRepositoryProvider.overrideWithValue(FakeFloTeamRepository()),
          floTeamPollIntervalProvider.overrideWithValue(
            const Duration(hours: 1),
          ),
          defaultAiModelProvider.overrideWith((ref) async => null),
          whatsAppSetupAvailableProvider.overrideWith((ref) => setupAvailable),
          // No branch: the setup page stops at "select a branch", offline.
          onlineShopBranchIdProvider.overrideWith((ref) => ''),
          whatsAppConnectionStateProvider.overrideWith(
            (ref) => _FixedConnection(connection),
          ),
          whatsappDittoThreadsProvider.overrideWith((ref) {
            onInboxOpen?.call();
            if (onInboxClose != null) ref.onDispose(onInboxClose);
            return Stream.value(threads);
          }),
          whatsappUnreadSignalProvider.overrideWith(
            (ref) => Stream.value(const {}),
          ),
          whatsappRecentThreadsProvider.overrideWith(
            (ref) => Stream.value(threads),
          ),
          whatsappBranchOpenerProvider.overrideWithValue(
            open ?? connector(() => http.Response('{"ok":true}', 200)),
          ),
          conversationProvider.overrideWith(
            (ref) => Stream.value([
              Conversation(
                id: 'conv-1',
                title: 'Customer chat',
                branchId: '1',
                createdAt: DateTime(2026),
              ),
            ]),
          ),
        ],
        child: MaterialApp(
          // The apps' theme, which also turns off google_fonts' runtime
          // fetching as they do. Left on, the setup page's app bar (Outfit)
          // fetches its font, and the load finishing after the first test
          // ends fails it with "an animation is still running".
          theme: FlipperTheme.light(),
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: AiScreen(chatService: chatService),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> drainSnackBar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  /// The setup page is open; it reports a change back to the screen.
  Future<void> expectSetupOpenedAndReportsBack(WidgetTester tester) async {
    await tester.pumpAndSettle();
    final page = find.byType(WhatsAppSetupPage);
    expect(page, findsOneWidget);
    expect(tester.widget<WhatsAppSetupPage>(page).branchId, '');
    tester.widget<WhatsAppSetupPage>(page).onChanged!();
    await tester.pump();
    expect(tester.takeException(), isNull);
    // The setup page's app bar loads its font late; let that frame land and
    // tear the screen down here so it can't outlive the test.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  group('WhatsApp setup entry points', () {
    testWidgets('the header chip opens the setup page', (tester) async {
      await pumpScreen(tester);

      await tester.tap(find.text(l10n.aiWhatsappConnect).first);
      await expectSetupOpenedAndReportsBack(tester);
    });

    testWidgets('the + menu item opens the setup page and closes the menu',
        (tester) async {
      await pumpScreen(tester);

      tester.widget<FloHeader>(find.byType(FloHeader)).onMenuToggle!();
      await tester.pump();
      final menu = find.byType(FloMenuPopover);
      expect(menu, findsOneWidget);
      tester.widget<FloMenuPopover>(menu).onWhatsApp!();
      await tester.pump();
      expect(find.byType(FloMenuPopover), findsNothing);

      await expectSetupOpenedAndReportsBack(tester);
    });

    testWidgets('New conversation from the + menu closes the menu',
        (tester) async {
      await pumpScreen(tester);

      tester.widget<FloHeader>(find.byType(FloHeader)).onMenuToggle!();
      await tester.pump();
      tester.widget<FloMenuPopover>(find.byType(FloMenuPopover)).onNewChat();
      await tester.pump();
      expect(find.byType(FloMenuPopover), findsNothing);
    });

    testWidgets('the locked Messages inbox opens the setup page',
        (tester) async {
      await pumpScreen(tester);

      tester
          .widget<FloHeader>(find.byType(FloHeader))
          .onModeChanged(FloPanelMode.messages);
      await tester.pumpAndSettle();
      final inbox = tester.widget<FloInboxView>(find.byType(FloInboxView));
      inbox.onConnect!();
      await expectSetupOpenedAndReportsBack(tester);
    });

    testWidgets('the full inbox is read only while Messages is open',
        (tester) async {
      var open = 0;
      await pumpScreen(
        tester,
        connection: const WhatsAppConnectionState(
          isConnected: true,
          phoneNumberId: 'pn-1',
          branchId: '1',
        ),
        onInboxOpen: () => open++,
        onInboxClose: () => open--,
      );
      // Ask Flo shows the unread count from the light signal only.
      expect(open, 0);

      void show(FloPanelMode mode) =>
          tester.widget<FloHeader>(find.byType(FloHeader)).onModeChanged(mode);
      show(FloPanelMode.messages);
      await tester.pumpAndSettle();
      expect(open, 1);

      show(FloPanelMode.askFlo);
      await tester.pumpAndSettle();
      expect(open, 0);
    });

    testWidgets('Personal or Local mode offers no WhatsApp setup anywhere',
        (tester) async {
      await pumpScreen(tester, setupAvailable: false);

      final header = tester.widget<FloHeader>(find.byType(FloHeader));
      expect(header.onConnectWhatsApp, isNull);
      expect(find.text(l10n.aiWhatsappConnect), findsNothing);

      header.onMenuToggle!();
      await tester.pump();
      expect(
        tester.widget<FloMenuPopover>(find.byType(FloMenuPopover)).onWhatsApp,
        isNull,
      );

      tester
          .widget<FloHeader>(find.byType(FloHeader))
          .onModeChanged(FloPanelMode.messages);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FloInboxView>(find.byType(FloInboxView)).onConnect,
        isNull,
      );
    });
  });

  group('replying to a WhatsApp customer from Ask Flo', () {
    /// Opens the customer's conversation from the phone drawer and answers.
    Future<void> reply(WidgetTester tester, String text) async {
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Customer chat'));
      await tester.pumpAndSettle();

      branchId = '1';
      await tester.enterText(
        find.descendant(
          of: find.byType(FloComposer),
          matching: find.byType(TextField),
        ),
        text,
      );
      tester.widget<FloComposer>(find.byType(FloComposer)).onSend();
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    // Narrow enough for the drawer, wide enough for the header row.
    const phone = Size(620, 1024);
    const connected = WhatsAppConnectionState(
      isConnected: true,
      phoneNumberId: 'pn-1',
      branchId: '1',
    );

    testWidgets('the phone drawer lists the customer chat', (tester) async {
      await pumpScreen(tester, size: phone, connection: connected);
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      expect(find.text('Customer chat'), findsOneWidget);
      // The drawer's first paint announces its fonts late; let that frame
      // land here so it can't outlive a later test.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('the phone drawer opens the setup page and closes itself',
        (tester) async {
      await pumpScreen(tester, size: phone);
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      tester
          .widget<ConversationList>(find.byType(ConversationList))
          .onConnectWhatsApp!();
      await expectSetupOpenedAndReportsBack(tester);
      expect(find.byType(ConversationList), findsNothing);
    });

    testWidgets('goes out from the branch number, quoting the customer',
        (tester) async {
      await pumpScreen(
        tester,
        size: phone,
        connection: connected,
        open: connector(() => http.Response('{"queued":true}', 409)),
      );
      await reply(tester, 'Yes, today');

      final sent = requests.single;
      expect(sent.url.path, '/api/whatsapp/send-text');
      expect(sent.headers['X-Flipper-Branch'], '1');
      expect(sent.headers['X-WhatsApp-Number'], 'pn-1');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['phone'], '250788000001');
      expect(body['text'], 'Yes, today');
      expect(body['reply_to_message_id'], 'wamid-1');
      expect(find.text(l10n.waReplyQueued), findsOneWidget);
      await drainSnackBar(tester);
    });

    testWidgets('a reply sent at once shows no queued notice', (tester) async {
      await pumpScreen(tester, size: phone, connection: connected);
      await reply(tester, 'Yes');

      expect(requests, hasLength(1));
      expect(find.text(l10n.waReplyQueued), findsNothing);
    });

    testWidgets('after a branch switch nothing goes out', (tester) async {
      await pumpScreen(
        tester,
        size: phone,
        connection: const WhatsAppConnectionState(
          isConnected: true,
          phoneNumberId: 'pn-1',
          branchId: 'other-branch',
        ),
      );
      await reply(tester, 'Yes');

      expect(requests, isEmpty);
      expect(
        find.textContaining(
          l10n.aiWhatsappSendMessageFailed(l10n.waReconnectBranch),
        ),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });

    testWidgets('a connector refusal is shown translated', (tester) async {
      await pumpScreen(
        tester,
        size: phone,
        connection: connected,
        open: connector(() => http.Response('{"error":"no"}', 403)),
      );
      await reply(tester, 'Yes');

      expect(
        find.textContaining(
          l10n.aiWhatsappSendMessageFailed(l10n.waSetupErrorForbidden),
        ),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });

    testWidgets('any other failure is shown as it is', (tester) async {
      await pumpScreen(
        tester,
        size: phone,
        connection: connected,
        open: (_) async => throw StateError('boom'),
      );
      await reply(tester, 'Yes');

      expect(
        find.textContaining(
          l10n.aiWhatsappSendMessageFailed('Bad state: boom'),
        ),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });
  });

  group('the day on the Ask Flo home', () {
    tearDown(() => AiScreen.clock = DateTime.now);

    testWidgets('an empty day waits for the server instead of showing 0',
        (tester) async {
      AiScreen.clock = () => DateTime(2026, 12, 22, 10);
      branchId = '1';
      final connector = _Connector();
      await pumpScreen(tester, chatService: connector);

      // The local day is empty, so the server's branch total is on its way.
      expect(connector.briefings, hasLength(1));
      expect(find.byType(FloSalesCard), findsNothing);

      connector.briefings.single.complete(_serverBriefing('300,000'));
      await tester.pump();
      // The server total keeps the numeric card (target and planner).
      expect(find.byType(FloSalesCard), findsOneWidget);
      expect(find.text('300,000 RWF'), findsOneWidget);
      expect(find.text(l10n.floBriefingTransactions(12)), findsOneWidget);
    });

    testWidgets('a failed server request leaves this device\'s day',
        (tester) async {
      AiScreen.clock = () => DateTime(2026, 12, 22, 10);
      branchId = '1';
      final connector = _Connector();
      await pumpScreen(tester, chatService: connector);
      expect(find.byType(FloSalesCard), findsNothing);

      connector.briefings.single.completeError(Exception('offline'));
      await tester.pump();
      await tester.pump();
      expect(find.text('0 RWF'), findsOneWidget);
    });

    testWidgets('at midnight the day resets and a late briefing is dropped',
        (tester) async {
      var now = DateTime(2026, 12, 22, 23, 59);
      AiScreen.clock = () => now;
      branchId = '1';
      final connector = _Connector();
      await pumpScreen(tester, chatService: connector);
      expect(connector.briefings, hasLength(1));

      now = DateTime(2026, 12, 23, 0, 0, 1);
      await tester.pump(const Duration(seconds: 60));
      // The new day's device total is empty, so the server's is asked for
      // again, and the placeholder shows meanwhile.
      expect(connector.briefings, hasLength(2));
      expect(find.byType(FloSalesCard), findsNothing);

      // A resume while it runs does not ask a second time.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      expect(connector.briefings, hasLength(2));

      // Yesterday's total arrives after midnight: it must not show.
      connector.briefings.first.complete(_serverBriefing('300,000'));
      await tester.pump();
      expect(find.text('300,000 RWF'), findsNothing);

      connector.briefings.last.complete(_serverBriefing('120,000'));
      await tester.pump();
      await tester.pump();
      expect(find.text('120,000 RWF'), findsOneWidget);
    });

    testWidgets('resuming on a new day fetches again and keeps only the new',
        (tester) async {
      var now = DateTime(2026, 12, 22, 10);
      AiScreen.clock = () => now;
      branchId = '1';
      final connector = _Connector();
      await pumpScreen(tester, chatService: connector);
      expect(connector.briefings, hasLength(1));

      now = DateTime(2026, 12, 23, 9);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      expect(connector.briefings, hasLength(2));

      // Resuming again the same day waits for the request already running.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      expect(connector.briefings, hasLength(2));

      connector.briefings.first.complete(_serverBriefing('300,000'));
      await tester.pump();
      expect(find.text('300,000 RWF'), findsNothing);

      connector.briefings.last.complete(_serverBriefing('120,000'));
      await tester.pump();
      await tester.pump();
      expect(find.text('120,000 RWF'), findsOneWidget);
    });

    testWidgets('a waiting customer opens in Messages with a reply drafted',
        (tester) async {
      AiScreen.clock = () => DateTime(2026, 12, 22, 10);
      branchId = '1';
      final connector = _Connector();
      final asked = DateTime.now().subtract(const Duration(hours: 1));
      await pumpScreen(
        tester,
        size: const Size(620, 1400),
        chatService: connector,
        connection: const WhatsAppConnectionState(
          isConnected: true,
          phoneNumberId: 'pn-1',
          branchId: '1',
        ),
        threads: [
          WhatsAppDittoThread(
            waId: '250788000009',
            displayName: 'Eric',
            messages: [
              WhatsAppDittoMessage(
                id: 'w1',
                phoneNumberId: 'pn-1',
                waId: '250788000009',
                from: '250788000009',
                body: 'Can you deliver today?',
                messageType: 'text',
                timestamp: asked,
                outbound: false,
              ),
            ],
          ),
        ],
      );
      connector.briefings.single.complete(_serverBriefing('0'));
      await tester.pump();

      await tester.ensureVisible(find.text('Eric'));
      await tester.tap(find.text('Eric'));
      await tester.pump();
      await tester.pump();
      final inbox = tester.widget<FloInboxView>(find.byType(FloInboxView));
      expect(inbox.initialWaId, '250788000009');
      expect(connector.drafts, ['Can you deliver today?']);
      expect(find.byType(FloWaiting), findsNothing);

      // Back on Ask Flo, the next Messages visit starts from the list.
      tester
          .widget<FloHeader>(find.byType(FloHeader))
          .onModeChanged(FloPanelMode.askFlo);
      await tester.pump();
      tester
          .widget<FloHeader>(find.byType(FloHeader))
          .onModeChanged(FloPanelMode.messages);
      await tester.pump();
      expect(
        tester.widget<FloInboxView>(find.byType(FloInboxView)).initialWaId,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 2));
    });
  });
}
