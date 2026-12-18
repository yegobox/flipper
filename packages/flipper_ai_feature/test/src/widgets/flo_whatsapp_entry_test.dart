import 'package:flipper_ai_feature/src/widgets/conversation_list.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_header.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// WhatsApp setup is offered only through a callback: null (Personal or Local
/// mode) hides every entry point, and a set one is what each entry calls.
Widget _app(Widget body) => MaterialApp(
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      // The test font draws every glyph a full em wide, which overflows the
      // popup menu's rows; draw it smaller.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(0.5),
        ),
        child: child!,
      ),
      home: Scaffold(body: body),
    );

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  group('FloHeader chips', () {
    Future<void> pumpHeader(
      WidgetTester tester, {
      required bool connected,
      VoidCallback? onConnect,
    }) async {
      _wide(tester);
      await tester.pumpWidget(_app(FloHeader(
        mode: FloPanelMode.askFlo,
        onModeChanged: (_) {},
        isMobile: false,
        whatsAppConnected: connected,
        onConnectWhatsApp: onConnect,
      )));
    }

    testWidgets('not connected and setup offered: the Connect chip opens it',
        (tester) async {
      var opened = 0;
      await pumpHeader(tester, connected: false, onConnect: () => opened++);

      await tester.tap(find.text(l10n.aiWhatsappConnect));
      expect(opened, 1);
    });

    testWidgets('not connected and setup not offered: no chip at all',
        (tester) async {
      await pumpHeader(tester, connected: false);

      expect(find.text(l10n.aiWhatsappConnect), findsNothing);
    });

    testWidgets('connected without setup: the WhatsApp chip still shows',
        (tester) async {
      await pumpHeader(tester, connected: true);

      expect(find.text('WhatsApp'), findsWidgets);
    });
  });

  group('FloMenuPopover', () {
    testWidgets('with setup offered, the WhatsApp item shows its state',
        (tester) async {
      var opened = 0;
      await tester.pumpWidget(_app(FloMenuPopover(
        onNewChat: () {},
        onWhatsApp: () => opened++,
        whatsAppConnected: true,
      )));

      expect(find.text(l10n.floChatWithFloAndCustomers), findsOneWidget);
      expect(find.text(l10n.floOn), findsOneWidget);
      await tester.tap(find.text(l10n.aiWhatsappConnect));
      expect(opened, 1);
    });

    testWidgets('an unconnected WhatsApp item reads Off', (tester) async {
      await tester.pumpWidget(_app(FloMenuPopover(
        onNewChat: () {},
        onWhatsApp: () {},
        whatsAppConnected: false,
      )));

      expect(find.text(l10n.floOff), findsOneWidget);
    });

    testWidgets('without setup, only New conversation is offered',
        (tester) async {
      await tester.pumpWidget(_app(FloMenuPopover(
        onNewChat: () {},
        onWhatsApp: null,
        whatsAppConnected: false,
      )));

      expect(find.text(l10n.floNewConversation), findsOneWidget);
      expect(find.text(l10n.aiWhatsappConnect), findsNothing);
      expect(find.byType(Divider), findsNothing);
    });
  });

  group('ConversationList add menu', () {
    Future<void> openMenu(
      WidgetTester tester, {
      VoidCallback? onConnect,
      VoidCallback? onNew,
    }) async {
      await tester.pumpWidget(_app(ConversationList(
        conversations: const [],
        currentConversationId: '',
        onConversationSelected: (_) {},
        onDeleteConversation: (_) {},
        onNewConversation: onNew ?? () {},
        onConnectWhatsApp: onConnect,
      )));
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
    }

    testWidgets('Connect WhatsApp calls the screen, not its own dialog',
        (tester) async {
      var opened = 0;
      await openMenu(tester, onConnect: () => opened++);

      await tester.tap(find.text(l10n.aiWhatsappConnect));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('New conversation still starts one', (tester) async {
      var started = 0;
      await openMenu(tester, onConnect: () {}, onNew: () => started++);

      await tester.tap(find.text(l10n.aiNewConversation));
      await tester.pumpAndSettle();
      expect(started, 1);
    });

    testWidgets('without setup the item is hidden', (tester) async {
      await openMenu(tester);

      expect(find.text(l10n.aiNewConversation), findsOneWidget);
      expect(find.text(l10n.aiWhatsappConnect), findsNothing);
    });
  });
}
