import 'dart:convert';
import 'package:flipper_dashboard/features/admin/widgets/whatsapp_setup_page.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flutter/material.dart';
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
}
