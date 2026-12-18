import 'dart:convert';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final existing in [true, false]) {
    testWidgets(
      'auto-detect, confirm and disconnect (existing app $existing)',
      (tester) async {
        Uri? browser;
        int changes = 0;
        int checks = 0;
        final client = WhatsAppBranchClient(
          branch: 'branch1',
          base: 'https://connector.example/',
          client: MockClient((request) async {
            expect(request.headers['X-Flipper-Branch'], 'branch1');
            final data = request.body.isEmpty ? {} : jsonDecode(request.body);
            http.Response ok(Map<String, dynamic> body) =>
                http.Response(jsonEncode(body), 200);
            switch (request.url.pathSegments.last) {
              case 'branch':
                return ok({
                  'connected': false,
                  'available': true,
                  'branch_name': 'Downtown',
                });
              case 'start':
                expect(data['existing'], existing);
                return ok({
                  'session': 'abc',
                  'config': '1',
                  'app': '2',
                  'version': 'v24.0',
                  'existing': existing,
                });
              case 'check':
                // No pairing code: the app only names its session.
                expect(data, {'session': 'abc'});
                checks++;
                if (checks == 1) {
                  // A dropped poll must not end the wait.
                  return http.Response('{"error":"busy"}', 503);
                }
                if (checks == 2) return ok({'pending': true});
                return ok({
                  'pending': false,
                  'display': '+12025550123',
                  'register': !existing,
                });
              case 'confirm':
                expect(data, {
                  'session': 'abc',
                  if (!existing) 'pin': '654321',
                });
                return ok({
                  'connected': true,
                  'display': '+12025550123',
                  'phone_number_id': '321',
                  'available': true,
                });
              case 'disconnect':
                expect(data['phone_number_id'], '321');
                return ok({'connected': false});
              default:
                throw StateError('unexpected route');
            }
          }),
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: WhatsAppSetupPage(
              branchId: 'branch1',
              openClient: () async => client,
              pollEvery: const Duration(milliseconds: 10),
              launch: (url) async {
                browser = url;
                return true;
              },
              onChanged: () {
                changes++;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        expect(find.text('Downtown'), findsOneWidget);
        final start = existing
            ? 'Use WhatsApp Business app'
            : 'Set up a new number';
        await tester.ensureVisible(find.text(start));
        await tester.tap(find.text(start));
        // The waiting spinner never settles; step the poll loop instead.
        await tester.pump();
        expect(browser!.query, isEmpty);
        expect(Uri.splitQueryString(browser!.fragment)['session'], 'abc');
        expect(find.text('Waiting for Meta…'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        for (var i = 0; i < 10 && checks < 3; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pumpAndSettle();
        expect(checks, 3);
        expect(
          find.byWidgetPredicate(
            (w) => w is SelectableText && w.data == '+12025550123',
          ),
          findsOneWidget,
        );
        expect(
          find.byType(TextField),
          existing ? findsNothing : findsOneWidget,
        );
        if (!existing) {
          await tester.enterText(find.byType(TextField), '654321');
          // The Connect button enables on the next frame.
          await tester.pump();
        }
        await tap('Connect this number');
        expect(changes, 1);
        await tap('Disconnect');
        await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
        await tester.pumpAndSettle();
        expect(changes, 2);
        expect(find.text('Connect this branch'), findsOneWidget);
      },
    );
  }

  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  /// A connector whose branch is not connected yet; [check] answers polls.
  WhatsAppBranchClient connector(http.Response Function() check) =>
      WhatsAppBranchClient(
        branch: 'branch1',
        base: 'https://connector.example/',
        client: MockClient((request) async {
          switch (request.url.pathSegments.last) {
            case 'branch':
              return http.Response(
                jsonEncode({'connected': false, 'available': true}),
                200,
              );
            case 'start':
              return http.Response(jsonEncode({'session': 'abc'}), 200);
            default:
              return check();
          }
        }),
      );

  Future<void> pumpPage(
    WidgetTester tester,
    WhatsAppBranchClient? client, {
    Duration sessionLength = const Duration(minutes: 15),
    bool opens = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: WhatsAppSetupPage(
          branchId: '',
          openClient: client == null ? null : () async => client,
          pollEvery: const Duration(milliseconds: 10),
          sessionLength: sessionLength,
          launch: (_) async => opens,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> startAndPoll(WidgetTester tester) async {
    await tester.ensureVisible(find.text(l10n.waSetupUseApp));
    await tester.tap(find.text(l10n.waSetupUseApp));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('a refused permission while waiting is shown, not retried', (
    tester,
  ) async {
    var checks = 0;
    await pumpPage(
      tester,
      connector(() {
        checks++;
        return http.Response('', 403);
      }),
    );
    await startAndPoll(tester);
    expect(checks, 1);
    expect(find.text(l10n.waSetupErrorForbidden), findsOneWidget);
    // Back at the start: a fresh session is one tap away.
    expect(find.text(l10n.waSetupWaiting), findsNothing);
    expect(find.text(l10n.waSetupUseApp), findsOneWidget);
  });

  testWidgets('an ended session reads from the code, in any language', (
    tester,
  ) async {
    await pumpPage(
      tester,
      connector(
        () => http.Response(
          jsonEncode({'code': 'expired', 'error': 'Sitzung abgelaufen'}),
          422,
        ),
      ),
    );
    await startAndPoll(tester);
    expect(find.text(l10n.waSetupErrorExpired), findsOneWidget);
    expect(find.text('Sitzung abgelaufen'), findsNothing);
    expect(find.text(l10n.waSetupUseApp), findsOneWidget);
  });

  testWidgets('running out of time leaves the waiting state', (tester) async {
    var checks = 0;
    await pumpPage(
      tester,
      connector(() {
        checks++;
        return http.Response(jsonEncode({'pending': true}), 200);
      }),
      sessionLength: const Duration(milliseconds: 35),
    );
    await tester.ensureVisible(find.text(l10n.waSetupUseApp));
    await tester.tap(find.text(l10n.waSetupUseApp));
    await tester.pump();
    expect(find.text(l10n.waSetupWaiting), findsOneWidget);
    // Real time: the deadline is a wall-clock instant.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(find.text(l10n.waSetupWaiting), findsNothing);
    expect(find.text(l10n.waSetupErrorExpired), findsOneWidget);
    expect(find.text(l10n.waSetupUseApp), findsOneWidget);
    final polled = checks;
    await tester.pump(const Duration(milliseconds: 100));
    expect(checks, polled);
  });

  testWidgets('a blocked browser says so', (tester) async {
    await pumpPage(
      tester,
      connector(() => http.Response(jsonEncode({'pending': true}), 200)),
      opens: false,
    );
    await tester.ensureVisible(find.text(l10n.waSetupUseApp));
    await tester.tap(find.text(l10n.waSetupUseApp));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.waSetupPopupsBlocked), findsOneWidget);
    // Leave the waiting state so the poll loop ends with the test.
    await tester.tap(find.text(l10n.waSetupStartOver));
    await tester.pumpAndSettle();
  });

  testWidgets('without a branch the page explains, then offers a retry', (
    tester,
  ) async {
    await pumpPage(tester, null);
    expect(find.text(l10n.waSetupErrorNoBranch), findsOneWidget);
    expect(find.text(l10n.waSetupTryAgain), findsOneWidget);
  });

  test('every error code has its own translated text', () {
    final texts = {
      for (final code in WhatsAppSetupErrorCode.values)
        code: whatsAppErrorText(l10n, WhatsAppSetupError(code, 'server')),
    };
    expect(texts.values.toSet(), hasLength(texts.length));
    expect(texts.values, isNot(contains('server')));
    expect(
      whatsAppErrorText(l10n, Exception('socket')),
      l10n.waSetupNetworkError,
    );
  });

  test('setup is offered only outside Personal mode', () {
    for (final shop in [true, false]) {
      final container = ProviderContainer(
        overrides: [onlineShopAvailableProvider.overrideWithValue(shop)],
      );
      addTearDown(container.dispose);
      expect(container.read(whatsAppSetupAvailableProvider), shop);
    }
  });
}
