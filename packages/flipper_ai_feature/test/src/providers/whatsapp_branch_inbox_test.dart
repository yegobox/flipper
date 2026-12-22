import 'dart:async';
import 'dart:convert';

import 'package:flipper_ai_feature/src/providers/whatsapp_connection_provider.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/services/whatsapp_connection_service.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

class _FixedConnection
    extends StateNotifier<AsyncValue<WhatsAppConnectionState>>
    implements WhatsAppConnectionNotifier {
  _FixedConnection(WhatsAppConnectionState state)
      : super(AsyncValue.data(state));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockService extends Mock implements WhatsAppConnectionService {}

Map<String, dynamic> _row(String id) => {
      '_id': id,
      'id': id,
      'phoneNumberId': '321',
      'waId': '250700000001',
      'from': '250700000001',
      'direction': 'inbound',
      'messageType': 'text',
      'messageBody': 'hello $id',
      'timestamp': '1700000000',
    };

void main() {
  const connected = WhatsAppConnectionState(
    isConnected: true,
    phoneNumberId: '321',
    branchId: 'b1',
  );

  /// Runs the inbox against [reply] (one response per poll, the last
  /// repeated) and returns every value or error it published.
  Future<({List<Object> events, List<String> branches, int polls})> run(
    List<http.Response Function()> reply, {
    WhatsAppConnectionState state = connected,
    int settle = 12,
    List<String?>? cursors,
    List<Map<String, String>>? queries,
    ProviderListenable<AsyncValue<Object>>? target,
  }) async {
    var polls = 0;
    final branches = <String>[];
    final container = ProviderContainer(
      overrides: [
        whatsAppConnectionStateProvider.overrideWith(
          (ref) => _FixedConnection(state),
        ),
        whatsappInboxPaceProvider.overrideWithValue(
          (
            fastest: const Duration(milliseconds: 1),
            slowest: const Duration(milliseconds: 2),
          ),
        ),
        whatsappBranchOpenerProvider.overrideWithValue((branch) async {
          branches.add(branch);
          return WhatsAppBranchClient(
            branch: branch,
            base: 'https://connector.example/',
            client: MockClient((request) async {
              cursors?.add(request.url.queryParameters["after"]);
              queries?.add(request.url.queryParameters);
              final i = polls < reply.length ? polls : reply.length - 1;
              polls++;
              return reply[i]();
            }),
          );
        }),
      ],
    );
    final events = <Object>[];
    final sub = container.listen(
      target ?? whatsappDittoThreadsProvider,
      (_, next) => next.when(
        data: (threads) => events.add(threads),
        error: (e, _) => events.add(e),
        loading: () {},
      ),
      fireImmediately: true,
    );
    for (var i = 0; i < settle; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    sub.close();
    container.dispose();
    return (events: events, branches: branches, polls: polls);
  }

  http.Response ok(List<Map<String, dynamic>> rows) =>
      http.Response(jsonEncode({'messages': rows}), 200);

  test('the next inbox request carries the connector revision', () async {
    final cursors = <String?>[];
    await run([
      () => http.Response('{"revision":"one","messages":[]}', 200),
      () => http.Response('{"messages":[]}', 200),
    ], cursors: cursors);
    expect(cursors.take(2), [null, 'one']);
  });

  test(
      'the unread signal reads a few rows, keeps only inbound ids and never '
      'long-polls', () async {
    final queries = <Map<String, String>>[];
    final result = await run([
      () => http.Response(
            jsonEncode({
              'revision': 'one',
              'messages': [
                _row('a'),
                {..._row('b'), 'direction': 'outbound'},
              ],
            }),
            200,
          ),
    ], queries: queries, target: whatsappUnreadSignalProvider);
    expect(result.events.single, {
      '250700000001': ['a'],
    });
    expect(queries.length, greaterThan(1));
    for (final query in queries) {
      expect(query['limit'], '$whatsappUnreadSignalLimit');
      expect(query.containsKey('after'), isFalse);
    }
  });

  test('a refused permission stops the unread signal too', () async {
    final result = await run(
      [() => http.Response('', 403)],
      target: whatsappUnreadSignalProvider,
    );
    expect(result.polls, 1);
    expect(result.events.single, isA<WhatsAppSetupError>());
  });

  test('not connected: no unread signal, no requests', () async {
    final result = await run(
      [
        () => ok([_row('a')])
      ],
      state: const WhatsAppConnectionState(branchId: 'b1'),
      target: whatsappUnreadSignalProvider,
    );
    expect(result.polls, 0);
    expect(result.events.single, isEmpty);
  });

  test('a failing first poll shows an error, then the threads', () async {
    final result = await run([
      () => http.Response('', 503),
      () => ok([_row('a')]),
    ]);
    expect(result.branches, ['b1']);
    expect(result.events.first, isA<WhatsAppSetupError>());
    final threads = result.events.last as List<WhatsAppDittoThread>;
    expect(threads.single.messages.single.body, 'hello a');
  });

  test('after the first result, failures keep the threads on screen', () async {
    final result = await run([
      () => ok([_row('a')]),
      () => http.Response('', 503),
    ]);
    expect(result.events.whereType<WhatsAppSetupError>(), isEmpty);
    expect(result.polls, greaterThan(2));
  });

  test('an unchanged inbox is published once', () async {
    final result = await run([
      () => ok([_row('a')])
    ]);
    expect(result.events.whereType<List<WhatsAppDittoThread>>(), hasLength(1));
    expect(result.polls, greaterThan(2));
  });

  test('a refused permission stops polling', () async {
    final result = await run([() => http.Response('', 403)]);
    expect(result.polls, 1);
    expect(
      (result.events.single as WhatsAppSetupError).code,
      WhatsAppSetupErrorCode.forbidden,
    );
  });

  test('not connected: an empty inbox, no requests', () async {
    final result = await run(
      [
        () => ok([_row('a')])
      ],
      state: const WhatsAppConnectionState(branchId: 'b1'),
    );
    expect(result.polls, 0);
    expect(result.events.single, isEmpty);
  });

  group('connection notifier', () {
    test('a branch switch mid-read never writes to the old notifier', () async {
      final service = _MockService();
      final reply = Completer<WhatsAppConnectionState>();
      when(() => service.getConnectionState(branchId: 'old'))
          .thenAnswer((_) => reply.future);
      final notifier = WhatsAppConnectionNotifier(service, branchId: 'old');
      notifier.dispose();
      reply.complete(connected);
      await Future<void>.delayed(Duration.zero);
      // Reaching here without a StateError is the assertion.
      verify(() => service.getConnectionState(branchId: 'old')).called(1);
    });

    test('a failed read after dispose is dropped too', () async {
      final service = _MockService();
      final reply = Completer<WhatsAppConnectionState>();
      when(() => service.getConnectionState(branchId: 'old'))
          .thenAnswer((_) => reply.future);
      final notifier = WhatsAppConnectionNotifier(service, branchId: 'old');
      notifier.dispose();
      reply.completeError(StateError('offline'));
      await Future<void>.delayed(Duration.zero);
    });

    test('connect and disconnect after dispose report failure', () async {
      final service = _MockService();
      when(() => service.getConnectionState(branchId: ''))
          .thenAnswer((_) async => const WhatsAppConnectionState());
      final connecting = Completer<WhatsAppConnectionState>();
      final disconnecting = Completer<WhatsAppConnectionState>();
      when(() => service.connect('321')).thenAnswer((_) => connecting.future);
      when(() => service.disconnect()).thenAnswer((_) => disconnecting.future);
      final notifier = WhatsAppConnectionNotifier(service);
      await Future<void>.delayed(Duration.zero);
      final connected = notifier.connect('321');
      final disconnected = notifier.disconnect();
      notifier.dispose();
      connecting.complete(
        const WhatsAppConnectionState(isConnected: true, phoneNumberId: '321'),
      );
      disconnecting.completeError(StateError('offline'));
      expect(await connected, isFalse);
      expect(await disconnected, isFalse);
    });

    test('a failed connect and a finished disconnect after dispose too',
        () async {
      final service = _MockService();
      when(() => service.getConnectionState(branchId: ''))
          .thenAnswer((_) async => const WhatsAppConnectionState());
      final connecting = Completer<WhatsAppConnectionState>();
      final disconnecting = Completer<WhatsAppConnectionState>();
      when(() => service.connect('321')).thenAnswer((_) => connecting.future);
      when(() => service.disconnect()).thenAnswer((_) => disconnecting.future);
      final notifier = WhatsAppConnectionNotifier(service);
      await Future<void>.delayed(Duration.zero);
      final connected = notifier.connect('321');
      final disconnected = notifier.disconnect();
      notifier.dispose();
      connecting.completeError(StateError('offline'));
      disconnecting.complete(const WhatsAppConnectionState());
      expect(await connected, isFalse);
      expect(await disconnected, isFalse);
    });
  });

  group('defaults', () {
    test('the inbox polls every 5 s after a change, 30 s when quiet', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final pace = container.read(whatsappInboxPaceProvider);
      expect(pace.fastest, const Duration(seconds: 5));
      expect(pace.slowest, const Duration(seconds: 30));
    });

    test('the branch opener refuses a missing branch', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final open = container.read(whatsappBranchOpenerProvider);
      await expectLater(open(''), throwsA(isA<WhatsAppSetupError>()));
    });
  });
}
