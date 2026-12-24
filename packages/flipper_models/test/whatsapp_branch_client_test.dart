import 'dart:async';
import 'dart:convert';

import 'package:flipper_models/order_form_whatsapp_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Records every request and answers from [reply].
class _Connector {
  _Connector(this.reply);
  final FutureOr<http.Response> Function(http.Request request) reply;
  final requests = <http.Request>[];

  WhatsAppBranchClient client({String branch = 'b1'}) => WhatsAppBranchClient(
    branch: branch,
    base: 'https://connector.example/',
    client: MockClient((request) async {
      requests.add(request);
      return reply(request);
    }),
  );
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

Future<WhatsAppSetupErrorCode> _codeOf(Future<Object?> call) async {
  try {
    await call;
  } on WhatsAppSetupError catch (e) {
    return e.code;
  }
  fail('expected a WhatsAppSetupError');
}

void main() {
  group('WhatsAppBranchClient', () {
    test('refuses a missing branch or an insecure connector', () {
      for (final (branch, base) in [
        ('', 'https://connector.example/'),
        ('b1', 'http://connector.example/'),
        ('b1', 'https:///'),
        ('b1', 'https://user:pw@connector.example/'),
      ]) {
        expect(
          () => WhatsAppBranchClient(branch: branch, base: base),
          throwsA(
            isA<WhatsAppSetupError>().having(
              (e) => e.code,
              'code',
              WhatsAppSetupErrorCode.noBranch,
            ),
          ),
        );
      }
    });

    test('the default transport is the data-connector client', () {
      WhatsAppBranchClient(
        branch: 'b1',
        base: 'https://connector.example/',
      ).close();
    });

    test('a host transport carries requests when it offers one', () async {
      addTearDown(() => whatsappWebTransport = null);
      final asked = <(String, String)>[];
      final requests = <http.Request>[];
      whatsappWebTransport = (base, branch) {
        asked.add((base, branch));
        if (branch != 'b1') return null;
        return MockClient((request) async {
          requests.add(request);
          return _json({'pending': true});
        });
      };

      final client = WhatsAppBranchClient(
        branch: 'b1',
        base: 'https://connector.example/',
      );
      expect(await client.check('s9'), {'pending': true});
      expect(requests.single.headers['X-Flipper-Branch'], 'b1');

      // No transport for this branch: the data-connector client instead.
      WhatsAppBranchClient(
        branch: 'b2',
        base: 'https://connector.example/',
      ).close();
      expect(asked, [
        ('https://connector.example/', 'b1'),
        ('https://connector.example/', 'b2'),
      ]);
    });

    test('maps HTTP failures to codes the UI translates', () async {
      final cases = <http.Response, WhatsAppSetupErrorCode>{
        http.Response('', 401): WhatsAppSetupErrorCode.signIn,
        http.Response('', 403): WhatsAppSetupErrorCode.forbidden,
        http.Response('', 404): WhatsAppSetupErrorCode.unavailable,
        http.Response('{"error":"busy"}', 503):
            WhatsAppSetupErrorCode.unavailable,
        http.Response('<html>bad gateway</html>', 400):
            WhatsAppSetupErrorCode.unavailable,
        http.Response('[]', 200): WhatsAppSetupErrorCode.unavailable,
        _json({'error': 'Setup expired. Start again in Flipper.'}, 422):
            WhatsAppSetupErrorCode.expired,
        _json({'code': 'expired', 'error': 'Sitzung abgelaufen'}, 422):
            WhatsAppSetupErrorCode.expired,
        _json({'code': 'SESSION_EXPIRED'}, 422): WhatsAppSetupErrorCode.expired,
        _json({'expired': true}, 422): WhatsAppSetupErrorCode.expired,
        _json({'code': 'already_linked'}, 422):
            WhatsAppSetupErrorCode.alreadyLinked,
        _json({
          'error':
              'This branch or WhatsApp account is already linked. '
              'Disconnect the previous link first.',
        }, 422): WhatsAppSetupErrorCode.alreadyLinked,
        _json({'message': 'Choose a six-digit WhatsApp PIN.'}, 400):
            WhatsAppSetupErrorCode.rejected,
        _json({'code': 42}, 400): WhatsAppSetupErrorCode.rejected,
        _json({'queued': false}, 409): WhatsAppSetupErrorCode.rejected,
      };
      for (final entry in cases.entries) {
        final client = _Connector((_) => entry.key).client();
        expect(
          await _codeOf(client.request('branch')),
          entry.value,
          reason: '${entry.key.statusCode} ${entry.key.body}',
        );
      }
    });

    test('keeps the server text for logs, never as the message', () async {
      final client = _Connector(
        (_) => _json({'error': 'Setup expired.'}, 422),
      ).client();
      try {
        await client.check('s1');
        fail('expected an error');
      } on WhatsAppSetupError catch (e) {
        expect(e.detail, 'Setup expired.');
        expect(e.terminal, isTrue);
        expect('$e', 'WhatsAppSetupError(expired: Setup expired.)');
      }
      const busy = WhatsAppSetupError(WhatsAppSetupErrorCode.unavailable);
      expect(busy.terminal, isFalse);
      expect('$busy', 'WhatsAppSetupError(unavailable)');
    });

    test('reply sends the number header, quoting when asked', () async {
      final connector = _Connector((request) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return body['text'] == 'later'
            ? _json({'queued': true}, 409)
            : _json({'ok': true});
      });
      final client = connector.client();

      expect(
        await client.reply('321', '250700', 'hi', replyTo: 'wamid.1'),
        isFalse,
      );
      expect(await client.reply('321', '250700', 'later'), isTrue);
      // A shop on the shared number sends no number header.
      await client.reply(null, '250700', 'shared', replyTo: '');

      final [first, second, third] = connector.requests;
      expect(first.url.path, '/api/whatsapp/send-text');
      expect(first.headers['X-Flipper-Branch'], 'b1');
      expect(first.headers['X-WhatsApp-Number'], '321');
      expect(jsonDecode(first.body), {
        'phone': '250700',
        'text': 'hi',
        'provider': 'meta',
        'reply_to_message_id': 'wamid.1',
      });
      expect(jsonDecode(second.body), isNot(contains('reply_to_message_id')));
      expect(third.headers.containsKey('X-WhatsApp-Number'), isFalse);
      expect(jsonDecode(third.body), isNot(contains('reply_to_message_id')));
    });

    test(
      'inbox asks for 1000 rows and keeps this number only, either key',
      () async {
        final connector = _Connector(
          (_) => _json({
            'messages': [
              {'_id': 'a', 'phoneNumberId': '321'},
              {'_id': 'b', 'phone_number_id': '321'},
              {'_id': 'c', 'phoneNumberId': 321},
              {'_id': 'd', 'phoneNumberId': '999'},
              {'_id': 'e'},
              'not a row',
            ],
          }),
        );
        final rows = await connector.client().inbox('321');
        expect(rows.map((r) => r['_id']), ['a', 'b', 'c']);
        final url = connector.requests.single.url;
        expect(url.path, '/api/whatsapp/messages');
        expect(url.queryParameters, {
          'phone_number_id': '321',
          'limit': '1000',
        });
        expect(
          connector.requests.single.headers.containsKey('X-WhatsApp-Number'),
          isFalse,
        );

        final empty = _Connector((_) => _json({})).client();
        expect(await empty.inbox('321', limit: 5), isEmpty);
      },
    );

    test('inbox sends the last revision and reports the next one', () async {
      final connector = _Connector(
        (_) => _json({'revision': 'two', 'messages': []}),
      );
      final revisions = <String?>[];
      await connector.client().inbox(
        '321',
        after: 'one',
        onRevision: revisions.add,
      );
      expect(connector.requests.single.url.queryParameters['after'], 'one');
      expect(revisions, ['two']);
    });

    test('inboundMedia returns bytes, or null on any failure', () async {
      final connector = _Connector(
        (request) => switch (request.url.queryParameters['message_id']) {
          'ok' => http.Response.bytes([1, 2, 3], 200),
          'empty' => http.Response.bytes([], 200),
          'gone' => http.Response('', 404),
          _ => throw http.ClientException('offline'),
        },
      );
      final client = connector.client();
      expect(
        await client.inboundMedia(phone: '321', messageId: 'ok', mediaId: 'm'),
        [1, 2, 3],
      );
      expect(connector.requests.single.headers['X-WhatsApp-Number'], '321');
      expect(connector.requests.single.url.queryParameters, {
        'message_id': 'ok',
        'media_id': 'm',
      });
      expect(await client.inboundMedia(messageId: 'empty'), isNull);
      expect(await client.inboundMedia(messageId: 'gone', mediaId: ''), isNull);
      expect(await client.inboundMedia(messageId: 'down'), isNull);
      expect(await client.inboundMedia(), isNull);
    });

    test(
      'start opens the signup page with the session in the fragment',
      () async {
        final connector = _Connector((_) => _json({'session': 'abc'}));
        final url = await connector.client().start(true);
        expect(url.path, '/api/whatsapp/signup');
        expect(url.query, isEmpty);
        expect(url.fragment, 'session=abc');
        expect(jsonDecode(connector.requests.single.body), {'existing': true});
      },
    );

    test(
      'status, confirm and disconnect keep the sender cache current',
      () async {
        var connected = false;
        final connector = _Connector((request) {
          switch (request.url.pathSegments.last) {
            case 'confirm':
              connected = true;
              return _json({'connected': true, 'phone_number_id': '321'});
            case 'disconnect':
              connected = false;
              return _json({'connected': false});
            default:
              return _json({'connected': connected});
          }
        });
        final client = connector.client(branch: 'cache-b');

        await client.status();
        expect(WhatsAppSenderCache.ownNumber('cache-b'), isFalse);

        // The next receipt right after connecting must not charge credits.
        await client.confirm('s1', '123456');
        expect(WhatsAppSenderCache.ownNumber('cache-b'), isTrue);
        expect(jsonDecode(connector.requests.last.body), {
          'session': 's1',
          'pin': '123456',
        });

        await client.disconnect('321');
        expect(WhatsAppSenderCache.ownNumber('cache-b'), isFalse);
        expect(jsonDecode(connector.requests.last.body), {
          'phone_number_id': '321',
        });

        await client.confirm('s2', null);
        expect(jsonDecode(connector.requests.last.body), {'session': 's2'});
        expect(WhatsAppSenderCache.ownNumber('cache-b'), isTrue);
      },
    );

    test('a failed confirm or disconnect leaves the cache alone', () async {
      WhatsAppSenderCache.remember('cache-f', true);
      final client = _Connector(
        (_) => http.Response('', 503),
      ).client(branch: 'cache-f');
      await expectLater(client.disconnect('321'), throwsA(isA<Exception>()));
      expect(WhatsAppSenderCache.ownNumber('cache-f'), isTrue);

      WhatsAppSenderCache.remember('cache-f', false);
      await expectLater(client.confirm('s', null), throwsA(isA<Exception>()));
      expect(WhatsAppSenderCache.ownNumber('cache-f'), isFalse);
    });

    test('check polls the session', () async {
      final connector = _Connector((_) => _json({'pending': true}));
      expect(await connector.client().check('s9'), {'pending': true});
      expect(connector.requests.single.url.path, '/api/whatsapp/branch/check');
    });
  });

  group('createOrderFormWhatsAppClient', () {
    test('carries the branch to the client', () async {
      final client = await createOrderFormWhatsAppClient(
        dataConnectorUrl: ' https://connector.example ',
        branchId: 'ticket-branch',
      );
      expect(client.branchId, 'ticket-branch');
      expect(client.baseUrl, 'https://connector.example/');
    });

    test('an opt-in reply also teaches the sender cache', () async {
      final client = OrderFormWhatsAppClient(
        baseUrl: 'https://connector.example/',
        branchId: 'b-optin',
        logHttp: false,
        httpClient: MockClient(
          (_) async => _json({
            'needs_opt_in': true,
            'queued': true,
            'sender': 'branch',
          }, 409),
        ),
      );
      final result = await client.sendText(phone: '1', text: 'hi');
      expect(result.needsOptIn, isTrue);
      expect(WhatsAppSenderCache.ownNumber('b-optin'), isTrue);
    });
  });
}
