import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperTheme;
import 'package:flipper_ai_feature/src/models/flo_models.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_home_view.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_waiting.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final now = DateTime.now();
final day = FloSalesDay(
    branchId: 'b1',
    date: now,
    revenue: 375000,
    sales: 15,
    units: 42,
    products: const [
      (name: 'Coffee beans · 1 kg', price: 25000.0),
      (name: 'Tea · 250 g', price: 5000.0),
      (name: 'Honey · 500 g', price: 8500.0)
    ]);
WhatsAppDittoThread chat(String name, int hours,
        {bool sent = false, bool imported = false}) =>
    WhatsAppDittoThread(waId: name, displayName: name, messages: [
      WhatsAppDittoMessage(
          id: name,
          phoneNumberId: 'shop',
          waId: name,
          from: name,
          body: name == 'Eric'
              ? 'Can you deliver this afternoon?'
              : 'Is the coffee still available?',
          messageType: 'text',
          timestamp: now.subtract(Duration(hours: hours)),
          outbound: sent,
          imported: imported)
    ]);
final chats = [
  chat('Aline', 2),
  chat('Eric', 5),
  chat('Answered', 1, sent: true),
  chat('Imported', 1, imported: true),
  chat('Yesterday', 24)
];

Widget home(double width, ValueChanged<String> open) => ProviderScope(
        overrides: [
          whatsappDittoThreadsProvider
              .overrideWith((ref) => Stream.value(chats)),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: FlipperTheme.light(),
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
              backgroundColor: const Color(0xfffbfcfe),
              body: SingleChildScrollView(
                child: FloHomeView(
                    shopName: 'Kigali Market',
                    isMobile: width < 600,
                    onSuggestionTap: (_) {},
                    openCustomer: open,
                    whatsAppConnected: true,
                    briefing: FloDailyBriefing(
                        day: day,
                        dateLabel: '',
                        headline: '',
                        bodyHtml: '',
                        stats: const [])),
              )),
        ));
void main() {
  test('use whole sales to cover a gap, with no projection at zero', () {
    expect(day.salesToReach(500001), 6);
    expect(day.salesToReach(375000), 0);
    expect(
        FloSalesDay(branchId: 'b1', date: now, revenue: 0, sales: 0, units: 0)
            .salesToReach(500000),
        isNull);
  });
  test('only unanswered live chats inside the window, oldest first', () {
    expect(waitingForReply(chats, now).map((t) => t.waId), ['Eric', 'Aline']);
  });
  for (final width in [320.0, 860.0]) {
    testWidgets('save a target and open the waiting customer at $width',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = Size(width, 1024);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? opened;
      await tester.pumpWidget(home(width, (id) => opened = id));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set target'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '500000');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('75%'), findsOneWidget);
      expect(find.textContaining('125,000'), findsOneWidget);
      expect(
          (await SharedPreferences.getInstance())
              .getInt('flo.salesTarget.b1.RWF'),
          500000);
      await tester.tap(find.text('Plan the next sales'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fill the gap +5'));
      await tester.pumpAndSettle();
      expect(find.text('Target reached'), findsOneWidget);
      expect(find.text('500,000 RWF'), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('375,000 RWF'), findsOneWidget);
      await tester.tap(find.text('Eric'));
      expect(opened, 'Eric');
      expect(find.text('Answered'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
