import 'package:flipper_ai_feature/src/providers/flo_unread.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_connection_provider.dart';
import 'package:flipper_ai_feature/src/services/whatsapp_connection_service.dart';
import 'package:flipper_ai_feature/src/team/flo_team_controller.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../helpers/mocks.dart';

class _Prefs extends Mock implements SharedPreferences {}

class _FixedConnection
    extends StateNotifier<AsyncValue<WhatsAppConnectionState>>
    implements WhatsAppConnectionNotifier {
  _FixedConnection(WhatsAppConnectionState state)
      : super(AsyncValue.data(state));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<WhatsAppDittoThread> _chats(List<String> names) =>
    WhatsAppDittoInbox.groupThreadsFromDocs([
      for (final name in names)
        {
          '_id': name,
          'waId': name,
          'from': name,
          'contactName': name,
          'messageBody': 'hi',
          'timestamp': '1700000000',
          'messageType': 'text',
          'direction': 'inbound',
        },
    ]);

void main() {
  group('read key', () {
    final box = MockBox();
    setUpAll(() {
      if (getIt.isRegistered<LocalStorage>()) getIt.unregister<LocalStorage>();
      getIt.registerSingleton<LocalStorage>(box);
    });
    tearDownAll(() => getIt.unregister<LocalStorage>());

    String? keyFor(WhatsAppConnectionState state) {
      final container = ProviderContainer(overrides: [
        whatsAppConnectionStateProvider.overrideWith(
          (ref) => _FixedConnection(state),
        ),
      ]);
      addTearDown(container.dispose);
      return container.read(inboxReadKeyProvider);
    }

    const linked = WhatsAppConnectionState(
      isConnected: true,
      phoneNumberId: 'pn-1',
      branchId: 'b1',
    );

    test('is per user, branch and number', () {
      when(() => box.getUserId()).thenReturn('u1');
      expect(keyFor(linked), 'flo.read.u1.b1.pn-1');
      expect(keyFor(const WhatsAppConnectionState(branchId: 'b1')), isNull);
    });

    test('is absent with no signed-in user', () {
      for (final user in [null, '']) {
        when(() => box.getUserId()).thenReturn(user);
        expect(keyFor(linked), isNull);
      }
    });
  });

  test('the rail dot reads the unread signal, not the full inbox', () async {
    SharedPreferences.setMockInitialValues({});
    var fullInbox = 0;
    final container = ProviderContainer(overrides: [
      floTeamUnreadProvider.overrideWithValue(0),
      inboxReadKeyProvider.overrideWithValue('k'),
      whatsappDittoThreadsProvider.overrideWith((ref) {
        fullInbox++;
        return Stream.value(_chats(['Aline']));
      }),
      whatsappUnreadSignalProvider.overrideWith(
        (ref) => Stream.value({
          'Aline': ['Aline'],
        }),
      ),
    ]);
    addTearDown(container.dispose);
    final dot = container.listen(floHasUnreadProvider, (_, __) {});
    for (var i = 0; i < 5 && !dot.read(); i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(dot.read(), isTrue);
    expect(container.read(unreadWhatsAppChatCountProvider), 1);
    expect(fullInbox, 0);
  });

  group('marking a chat read', () {
    late _Prefs prefs;
    late WidgetRef widgetRef;
    late ProviderContainer container;

    Future<void> pump(
      WidgetTester tester,
      List<WhatsAppDittoThread> threads,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            floReadPrefsProvider.overrideWith((ref) async => prefs),
            inboxReadKeyProvider.overrideWithValue('k'),
            whatsappDittoThreadsProvider.overrideWith(
              (ref) => Stream.value(threads),
            ),
          ],
          child: Consumer(
            builder: (context, ref, _) {
              widgetRef = ref;
              ref.watch(unreadWhatsAppChatsProvider);
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pump();
      container = ProviderScope.containerOf(
        tester.element(find.byType(SizedBox)),
      );
    }

    setUp(() {
      prefs = _Prefs();
      when(() => prefs.getStringList(any())).thenReturn(null);
    });

    testWidgets('a failed save keeps the chat unread; the next mark saves it',
        (tester) async {
      final answers = <Future<bool> Function()>[
        () => Future<bool>.error(StateError('disk full')),
        () async => false,
        () async => true,
      ];
      when(() => prefs.setStringList(any(), any()))
          .thenAnswer((_) => answers.removeAt(0)());
      final chats = _chats(['Aline']);
      await pump(tester, chats);
      expect(container.read(unreadWhatsAppChatsProvider), {'Aline'});

      await markWhatsAppRead(widgetRef, chats.single);
      expect(container.read(unreadWhatsAppChatsProvider), {'Aline'});
      await markWhatsAppRead(widgetRef, chats.single);
      expect(container.read(unreadWhatsAppChatsProvider), {'Aline'});
      await markWhatsAppRead(widgetRef, chats.single);
      expect(container.read(unreadWhatsAppChatsProvider), isEmpty);
      verify(() => prefs.setStringList('k', ['Aline'])).called(3);

      // Already read: nothing more to save.
      await markWhatsAppRead(widgetRef, chats.single);
      verifyNever(() => prefs.setStringList(any(), any()));
    });

    testWidgets('past 2000 ids, only ids still in the inbox are kept',
        (tester) async {
      when(() => prefs.getStringList('k'))
          .thenReturn([for (var i = 0; i < 2000; i++) 'old-$i']);
      when(() => prefs.setStringList(any(), any()))
          .thenAnswer((_) async => true);
      final chats = _chats(['Aline', 'Eric']);
      await pump(tester, chats);

      await markWhatsAppRead(widgetRef, chats.first);
      final saved = verify(() => prefs.setStringList('k', captureAny()))
          .captured
          .single as List<String>;
      expect(saved, unorderedEquals(['Aline']));
      expect(container.read(unreadWhatsAppChatsProvider), {'Eric'});
    });
  });
}
