import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipper_ai_feature/src/models/flo_models.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_connection_provider.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/services/flo_chat_service.dart';
import 'package:flipper_ai_feature/src/services/whatsapp_connection_service.dart';
import 'package:flipper_ai_feature/src/theme/flo_theme.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_inbox_view.dart';
import 'package:flipper_localize/flipper_localize.dart';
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
import 'package:supabase_models/brick/repository/storage.dart';

import '../../helpers/mocks.dart';
import 'ink_free_button_finders.dart';

class _FixedConnection
    extends StateNotifier<AsyncValue<WhatsAppConnectionState>>
    implements WhatsAppConnectionNotifier {
  _FixedConnection(WhatsAppConnectionState state)
      : super(AsyncValue.data(state));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chat extends Mock implements FloChatService {}

class _FakeFilePicker extends FilePicker {
  Uint8List? savedBytes;

  /// Thrown instead of saving.
  Object? failure;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    if (failure case final failure?) throw failure;
    savedBytes = bytes;
    return '/tmp/$fileName';
  }
}

const _waId = '250788000001';

const _connected = WhatsAppConnectionState(
  isConnected: true,
  phoneNumberId: 'pn-1',
  branchId: 'b1',
);

WhatsAppDittoThread _thread(List<WhatsAppDittoMessage> messages) =>
    WhatsAppDittoThread(waId: _waId, displayName: 'Aline', messages: messages);

WhatsAppDittoMessage _text(String id) => WhatsAppDittoMessage(
      id: id,
      phoneNumberId: 'pn-1',
      waId: _waId,
      from: _waId,
      body: 'Do you have rice?',
      messageType: 'text',
      timestamp: DateTime(2026, 11, 21, 10, 30),
      outbound: false,
    );

/// A PDF whose bytes are not on the message: only a link (or nothing).
WhatsAppDittoMessage _remotePdf({String? mediaUrl}) => WhatsAppDittoMessage(
      id: 'pdf-1',
      phoneNumberId: 'pn-1',
      waId: _waId,
      from: _waId,
      body: 'invoice.pdf',
      messageType: 'document',
      timestamp: DateTime(2026, 11, 21, 10, 30),
      outbound: false,
      filename: 'invoice.pdf',
      mimeType: 'application/pdf',
      mediaId: 'media-1',
      mediaUrl: mediaUrl,
    );

void main() {
  final box = MockBox();
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  setUpAll(() {
    if (getIt.isRegistered<LocalStorage>()) getIt.unregister<LocalStorage>();
    getIt.registerSingleton<LocalStorage>(box);
  });

  setUp(() {
    reset(box);
    when(() => box.getBusinessId()).thenReturn('biz-1');
    // No branch: the draft loader stays idle.
    when(() => box.getBranchId()).thenReturn(null);
  });

  /// The connector behind the inbox; records every request.
  final requests = <http.Request>[];
  WhatsAppBranchClient client(
    String branch,
    FutureOr<http.Response> Function(http.Request) reply,
  ) =>
      WhatsAppBranchClient(
        branch: branch,
        base: 'https://connector.example/',
        client: MockClient((request) async {
          requests.add(request);
          return reply(request);
        }),
      );

  Future<void> pumpInbox(
    WidgetTester tester, {
    bool connected = true,
    VoidCallback? onConnect,
    WhatsAppConnectionState connection = _connected,
    Stream<List<WhatsAppDittoThread>>? threads,
    List<WhatsAppDittoThread>? everyPoll,
    Future<WhatsAppBranchClient> Function(String)? open,
    VoidCallback? onThreadsBuild,
    FloChatService? chatService,
    Size size = const Size(1400, 900),
    String? initialWaId,
  }) async {
    requests.clear();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          whatsAppConnectionStateProvider.overrideWith(
            (ref) => _FixedConnection(connection),
          ),
          whatsappDittoThreadsProvider.overrideWith((ref) {
            onThreadsBuild?.call();
            return threads ?? Stream.value(everyPoll ?? const []);
          }),
          whatsappBranchOpenerProvider.overrideWithValue(
            open ??
                (branch) async => client(
                      branch,
                      (_) => http.Response('{"ok":true}', 200),
                    ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: FloInboxView(
              initialWaId: initialWaId,
              connected: connected,
              onConnect: onConnect,
              chatService: chatService ?? FloChatService(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openThread(WidgetTester tester) async {
    await tester.tap(find.text('Aline').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Types [text] and taps the 42x42 gradient send button.
  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).last, text);
    final sendBg = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.constraints ==
              const BoxConstraints.tightFor(width: 42, height: 42) &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).gradient == FloTheme.gradBtn,
    );
    final sendIcon =
        find.descendant(of: sendBg, matching: find.byType(Center)).first;
    await tester.tap(buttonInkWell(sendIcon));
    await tester.pump();
    await tester.pump();
  }

  Future<void> drainSnackBar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('locked without setup: the explanation, no Connect button',
      (tester) async {
    await pumpInbox(tester, connected: false);

    expect(find.text(l10n.aiWhatsappConnect), findsNothing);
  });

  testWidgets('an inbox that cannot be read says why and offers Retry',
      (tester) async {
    var builds = 0;
    await pumpInbox(
      tester,
      threads: Stream.error(
        const WhatsAppSetupError(WhatsAppSetupErrorCode.forbidden),
      ),
      onThreadsBuild: () => builds++,
    );
    await tester.pump();

    expect(
      find.text(l10n.aiWhatsappReadInboxFailed(l10n.waSetupErrorForbidden)),
      findsOneWidget,
    );

    expect(builds, 1);
    await tester.tap(find.text(l10n.retry));
    await tester.pump();
    expect(builds, 2);
  });

  testWidgets('the list re-renders on its own every 30 seconds',
      (tester) async {
    await pumpInbox(tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]));
    await tester.pump();
    expect(find.text('Aline'), findsWidgets);

    await tester.pump(const Duration(seconds: 30));
    expect(find.text('Aline'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('list and thread', () {
    testWidgets('refresh asks again; tapping the open chat keeps it',
        (tester) async {
      var builds = 0;
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        onThreadsBuild: () => builds++,
      );
      await tester.pump();
      await openThread(tester);
      await tester.enterText(find.byType(TextField).last, 'typed');
      await openThread(tester);
      expect(find.text('typed'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pump();
      expect(builds, 2);
    });

    testWidgets('a chat that leaves the inbox closes its thread',
        (tester) async {
      final threads = StreamController<List<WhatsAppDittoThread>>();
      addTearDown(threads.close);
      await pumpInbox(tester, threads: threads.stream);
      threads.add([
        _thread([_text('m1')])
      ]);
      await tester.pump();
      await openThread(tester);
      expect(find.byType(TextField), findsNWidgets(2));

      threads.add(const []);
      await tester.pump();
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('on a phone the thread opens full screen and Back returns',
        (tester) async {
      await pumpInbox(
        tester,
        size: const Size(390, 800),
        everyPoll: [
          _thread([_text('m1')]),
        ],
      );
      await tester.pump();
      await openThread(tester);
      expect(find.byIcon(Icons.search), findsNothing);

      // Draft and Send work from the full-screen thread too.
      await tester.tap(find.text(l10n.aiWhatsappDraft));
      await tester.pump();
      await send(tester, 'Hello');
      expect(requests.single.url.path, '/api/whatsapp/send-text');

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump();
      expect(find.byIcon(Icons.search), findsOneWidget);
    });

    testWidgets('Flo drafts a reply; Draft asks again', (tester) async {
      when(() => box.getBranchId()).thenReturn('br-1');
      final chat = _Chat();
      final answers = [
        Completer<FloWhatsAppDraft>(),
        Completer<FloWhatsAppDraft>()
      ];
      var asked = 0;
      when(
        () => chat.requestDraft(
          branchId: any(named: 'branchId'),
          customerMessage: any(named: 'customerMessage'),
        ),
      ).thenAnswer((_) => answers[asked++].future);
      await pumpInbox(
        tester,
        chatService: chat,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
      );
      await tester.pump();
      await openThread(tester);
      answers[0].complete(const FloWhatsAppDraft(src: 't', draft: 'We do'));
      await tester.pump();
      // On the draft card and in the reply box.
      expect(find.text('We do'), findsNWidgets(2));

      await tester.tap(find.text(l10n.aiWhatsappDraft));
      await tester.pump();
      answers[1].complete(const FloWhatsAppDraft(src: 't', draft: 'Yes'));
      await tester.pump();
      expect(find.text('Yes'), findsNWidgets(2));
      expect(asked, 2);
    });

    testWidgets('a chat opened from the waiting list gets its draft too',
        (tester) async {
      when(() => box.getBranchId()).thenReturn('br-1');
      final chat = _Chat();
      final asked = <String>[];
      when(
        () => chat.requestDraft(
          branchId: any(named: 'branchId'),
          customerMessage: any(named: 'customerMessage'),
        ),
      ).thenAnswer((i) async {
        asked.add(i.namedArguments[#customerMessage] as String);
        return const FloWhatsAppDraft(src: 't', draft: 'We do');
      });
      await pumpInbox(
        tester,
        chatService: chat,
        initialWaId: _waId,
        size: const Size(400, 900),
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
      );
      await tester.pump();
      await tester.pump();

      // The thread itself is open on the phone, not the list.
      expect(find.text('Do you have rice?'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(asked, ['Do you have rice?']);
      expect(find.text('We do'), findsNWidgets(2));

      // Only once: later rebuilds do not ask again.
      await tester.pump(const Duration(seconds: 1));
      expect(asked, hasLength(1));
    });
  });

  group('reply', () {
    testWidgets('text typed while sending is kept', (tester) async {
      final answer = Completer<http.Response>();
      await pumpInbox(
        tester,
        // Sending reloads the inbox, so every load has the chat.
        everyPoll: [
          _thread([_text('m1')])
        ],
        open: (branch) async => client(branch, (_) => answer.future),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');
      // The box is locked while sending; the text changes underneath it.
      tester.widget<TextField>(find.byType(TextField).last).controller!.text =
          'And more';
      answer.complete(http.Response('{"ok":true}', 200));
      await tester.pump();
      await tester.pump();

      expect(requests.single.url.path, '/api/whatsapp/send-text');
      expect(find.text('And more'), findsOneWidget);
    });

    testWidgets('goes out through the branch that scoped the inbox',
        (tester) async {
      final opened = <String>[];
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (branch) async {
          opened.add(branch);
          return client(branch, (_) => http.Response('{"ok":true}', 200));
        },
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Yes we do');

      expect(opened, ['b1']);
      final sent = requests.single;
      expect(sent.url.path, '/api/whatsapp/send-text');
      expect(sent.headers['X-Flipper-Branch'], 'b1');
      expect(sent.headers['X-WhatsApp-Number'], 'pn-1');
      expect(jsonDecode(sent.body), containsPair('phone', _waId));
      expect(jsonDecode(sent.body), containsPair('text', 'Yes we do'));
      expect(find.text(l10n.waReplyQueued), findsNothing);
    });

    testWidgets('a legacy number sends without the number header',
        (tester) async {
      await pumpInbox(
        tester,
        connection: const WhatsAppConnectionState(
          isConnected: true,
          phoneNumberId: 'pn-1',
          branchId: 'b1',
          legacy: true,
        ),
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      expect(requests.single.headers.containsKey('X-WhatsApp-Number'), false);
    });

    testWidgets('a queued reply says it waits for the customer',
        (tester) async {
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (branch) async => client(
          branch,
          (_) => http.Response('{"queued":true}', 409),
        ),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      expect(find.text(l10n.waReplyQueued), findsOneWidget);
      await drainSnackBar(tester);
    });

    testWidgets('no usable number: nothing is sent, and the user is told',
        (tester) async {
      var opened = 0;
      await pumpInbox(
        tester,
        connection: const WhatsAppConnectionState(branchId: 'b1'),
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (branch) async {
          opened++;
          return client(branch, (_) => http.Response('{}', 200));
        },
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      expect(opened, 0);
      expect(
        find.text(l10n.aiWhatsappSendFailed(l10n.waSetupErrorNoBranch)),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });

    testWidgets('a connector refusal is shown translated', (tester) async {
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (branch) async =>
            client(branch, (_) => http.Response('{"error":"no"}', 403)),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      expect(
        find.text(l10n.aiWhatsappSendFailed(l10n.waSetupErrorForbidden)),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });

    testWidgets('any other failure is shown as it is', (tester) async {
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (_) async => throw StateError('boom'),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      expect(
        find.text(l10n.aiWhatsappSendFailed('Bad state: boom')),
        findsOneWidget,
      );
      await drainSnackBar(tester);
    });

    testWidgets('leaving the inbox mid-send touches nothing after',
        (tester) async {
      final answer = Completer<http.Response>();
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_text('m1')])
        ]),
        open: (branch) async => client(branch, (_) => answer.future),
      );
      await tester.pump();
      await openThread(tester);
      await send(tester, 'Hello');

      await tester.pumpWidget(const SizedBox());
      answer.complete(http.Response('{"queued":true}', 409));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text(l10n.waReplyQueued), findsNothing);
    });
  });

  group('PDF without its bytes on the message', () {
    late _FakeFilePicker picker;

    setUp(() {
      picker = _FakeFilePicker();
      FilePicker.platform = picker;
    });

    Future<void> tapPdf(WidgetTester tester) async {
      await tester.runAsync(() async {
        await tester.tap(find.text('PDF document'));
        // The link (if any) fails in tests; then the connector is asked.
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      await tester.pump();
    }

    testWidgets('is fetched through the connector for the inbox number',
        (tester) async {
      final pdf = Uint8List.fromList(utf8.encode('%PDF-1.4 remote'));
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_remotePdf(mediaUrl: 'https://cdn.example/x.pdf')]),
        ]),
        open: (branch) async =>
            client(branch, (_) => http.Response.bytes(pdf, 200)),
      );
      await tester.pump();
      await openThread(tester);
      await tapPdf(tester);

      final fetch = requests.single;
      expect(fetch.url.path, '/api/whatsapp/inbound-media');
      expect(fetch.url.queryParameters, {
        'message_id': 'pdf-1',
        'media_id': 'media-1',
      });
      expect(fetch.headers['X-WhatsApp-Number'], 'pn-1');
      expect(picker.savedBytes, pdf);
      await drainSnackBar(tester);
    });

    testWidgets('a file that cannot be saved says why', (tester) async {
      picker.failure = Exception('disk full');
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_remotePdf(mediaUrl: 'https://cdn.example/x.pdf')]),
        ]),
        open: (branch) async =>
            client(branch, (_) => http.Response.bytes([1, 2, 3], 200)),
      );
      await tester.pump();
      await openThread(tester);
      await tapPdf(tester);

      expect(find.text(l10n.aiWhatsappDownloadFailed('Exception: disk full')),
          findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      await drainSnackBar(tester);
    });

    testWidgets('without a connection it cannot be had', (tester) async {
      await pumpInbox(
        tester,
        connection: const WhatsAppConnectionState(branchId: 'b1'),
        // Not connected for sending, but the list still renders.
        threads: Stream.value([
          _thread([_remotePdf()])
        ]),
      );
      await tester.pump();
      await openThread(tester);
      await tapPdf(tester);

      expect(requests, isEmpty);
      expect(picker.savedBytes, isNull);
      expect(find.text(l10n.aiWhatsappPdfDownloadFailed), findsOneWidget);
      await drainSnackBar(tester);
    });

    testWidgets('a connector that cannot be opened reads as a failed download',
        (tester) async {
      await pumpInbox(
        tester,
        threads: Stream.value([
          _thread([_remotePdf()])
        ]),
        open: (_) async =>
            throw const WhatsAppSetupError(WhatsAppSetupErrorCode.noBranch),
      );
      await tester.pump();
      await openThread(tester);
      await tapPdf(tester);

      expect(picker.savedBytes, isNull);
      expect(find.text(l10n.aiWhatsappPdfDownloadFailed), findsOneWidget);
      await drainSnackBar(tester);
    });
  });
}
