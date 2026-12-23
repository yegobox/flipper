import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperTheme;
import 'package:flipper_ai_feature/src/models/flo_models.dart';
import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_home_view.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_sales_day.dart';
import 'package:flipper_ai_feature/src/widgets/flo/flo_waiting.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_services/whatsapp_ditto_inbox.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// A Windows till whose prefs file is NUL-filled: every read and write throws.
class _CorruptStore extends SharedPreferencesStorePlatform {
  Never _fail() => throw const FormatException('Unexpected character');

  @override
  Future<Map<String, Object>> getAll() async => _fail();

  @override
  Future<bool> clear() async => _fail();

  @override
  Future<bool> remove(String key) async => _fail();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      _fail();
}

/// Reads work; every write is refused.
class _ReadOnlyStore extends SharedPreferencesStorePlatform {
  _ReadOnlyStore([this.stored = const {}]);
  final Map<String, Object> stored;

  @override
  Future<Map<String, Object>> getAll() async => Map.of(stored);

  @override
  Future<bool> clear() async => false;

  @override
  Future<bool> remove(String key) async => false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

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
          whatsappRecentThreadsProvider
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

/// The home alone, with [briefing] and no WhatsApp.
Widget dayHome(FloDailyBriefing? briefing,
        {bool loading = false,
        ValueChanged<String>? onSuggestionTap,
        Locale? locale}) =>
    ProviderScope(
      child: MaterialApp(
        locale: locale,
        theme: FlipperTheme.light(),
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: FloHomeView(
              shopName: 'Kigali Market',
              onSuggestionTap: onSuggestionTap ?? (_) {},
              briefing: briefing,
              briefingLoading: loading,
            ),
          ),
        ),
      ),
    );

FloDailyBriefing withDay(FloSalesDay day, {bool empty = false}) =>
    FloDailyBriefing(
        day: day,
        dateLabel: '',
        headline: '',
        bodyHtml: '',
        stats: const [],
        empty: empty);

Future<void> sizeTo(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 1024);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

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

  testWidgets('an empty day shows the placeholder while the server loads',
      (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({});
    final empty = withDay(
        FloSalesDay(branchId: 'b1', date: now, revenue: 0, sales: 0, units: 0),
        empty: true);
    await tester.pumpWidget(dayHome(empty, loading: true));
    await tester.pump();
    expect(find.byType(FloSalesCard), findsNothing);

    await tester.pumpWidget(dayHome(empty));
    await tester.pumpAndSettle();
    expect(find.byType(FloSalesCard), findsOneWidget);
    expect(find.text('0 RWF'), findsOneWidget);
    // No average and no sales-needed estimate on a day with no sales.
    expect(find.textContaining('Average sale'), findsNothing);
  });

  testWidgets('a saved target can be removed', (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({'flo.salesTarget.b1.RWF': 500000});
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    expect(find.text('Daily sales target · 500,000 RWF'), findsOneWidget);

    await tester.tap(find.text('Daily sales target · 500,000 RWF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Set target'), findsOneWidget);
    expect(
        (await SharedPreferences.getInstance())
            .containsKey('flo.salesTarget.b1.RWF'),
        isFalse);
  });

  testWidgets('copy puts the whole day on the clipboard', (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({'flo.salesTarget.b1.RWF': 500000});
    String? copied;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Copy daily summary'));
    await tester.pump();
    final date =
        '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}';
    expect(
        copied,
        [
          'Kigali Market · $date',
          'Revenue: 375,000 RWF',
          'Sales: 15',
          'Units sold: 42',
          'Average sale: 25,000 RWF',
          'Daily sales target: 500,000 RWF',
        ].join('\n'));
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a corrupt prefs file never breaks the card', (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _CorruptStore();
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({});
    });
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Set target'), findsOneWidget);

    await tester.tap(find.text('Set target'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '400000');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't save the target. Please try again."),
        findsOneWidget);
    expect(find.text('Set target'), findsOneWidget);

    // The store is readable again: Retry saves what was typed.
    SharedPreferences.setMockInitialValues({});
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Daily sales target · 400,000 RWF'), findsOneWidget);
    expect(
        (await SharedPreferences.getInstance())
            .getInt('flo.salesTarget.b1.RWF'),
        400000);
  });

  testWidgets('a refused write says so', (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _ReadOnlyStore();
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({});
    });
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set target'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '400000');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't save the target. Please try again."),
        findsOneWidget);
    expect(find.text('Set target'), findsOneWidget);
  });

  testWidgets('the total asks Flo about today; the planner steps one sale',
      (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({'flo.salesTarget.b1.RWF': 500000});
    String? asked;
    await tester
        .pumpWidget(dayHome(withDay(day), onSuggestionTap: (q) => asked = q));
    await tester.pumpAndSettle();

    await tester.tap(find.text('375,000 RWF'));
    expect(asked, isNotEmpty);

    await tester.tap(find.text('Plan the next sales'));
    await tester.pumpAndSettle();
    final remove = find.ancestor(
        of: find.byTooltip('Remove · Tea · 250 g'),
        matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(remove).onPressed, isNull);
    await tester.tap(find.byTooltip('Add · Tea · 250 g'));
    await tester.pumpAndSettle();
    expect(find.text('380,000 RWF'), findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('380,000 RWF'), findsNothing);
    expect(tester.widget<IconButton>(remove).onPressed, isNull);
  });

  testWidgets('another branch drops the old target and reads its own',
      (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({
      'flo.salesTarget.b1.RWF': 500000,
      'flo.salesTarget.b2.RWF': 200000,
    });
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    expect(find.text('Daily sales target · 500,000 RWF'), findsOneWidget);

    await tester.pumpWidget(dayHome(withDay(FloSalesDay(
        branchId: 'b2', date: now, revenue: 1000, sales: 1, units: 1))));
    await tester.pumpAndSettle();
    expect(find.text('Daily sales target · 500,000 RWF'), findsNothing);
    expect(find.text('Daily sales target · 200,000 RWF'), findsOneWidget);
  });

  testWidgets('the keyboard done key saves a target, never an empty one',
      (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set target'));
    await tester.pumpAndSettle();

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '300000');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Daily sales target · 300,000 RWF'), findsOneWidget);
  });

  testWidgets('more than three waiting chats fold behind View All',
      (tester) async {
    await sizeTo(tester, 860);
    final many = [for (var i = 1; i <= 5; i++) chat('Customer $i', i)];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        whatsappRecentThreadsProvider.overrideWith((ref) => Stream.value(many)),
      ],
      child: MaterialApp(
        theme: FlipperTheme.light(),
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(
            body: SingleChildScrollView(child: FloWaiting(open: (_) {}))),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(3));

    await tester.tap(find.text('View All'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(5));

    await tester.tap(find.text('Show less'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(3));
  });

  testWidgets('a refused save or removal never shows after reopening',
      (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _ReadOnlyStore();
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({});
    });
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set target'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '400000');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    expect(find.text('Set target'), findsOneWidget);

    // A stored target the store refuses to delete stays shown.
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance =
        _ReadOnlyStore({'flutter.flo.salesTarget.b1.RWF': 500000});
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Daily sales target · 500,000 RWF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't save the target. Please try again."),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(dayHome(withDay(day)));
    await tester.pumpAndSettle();
    expect(find.text('Daily sales target · 500,000 RWF'), findsOneWidget);
  });

  testWidgets('numbers use the app language separators', (tester) async {
    await sizeTo(tester, 860);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(dayHome(withDay(day), locale: const Locale('fr')));
    await tester.pumpAndSettle();
    final french = NumberFormat('#,##0', 'fr').format(375000);
    expect(french, isNot('375,000'));
    expect(find.text('$french RWF'), findsOneWidget);
    expect(find.text('375,000 RWF'), findsNothing);

    // intl has no Kinyarwanda data: English separators, never a crash.
    await tester.pumpWidget(dayHome(withDay(day), locale: const Locale('rw')));
    await tester.pumpAndSettle();
    expect(find.text('375,000 RWF'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('a reaction stub is not a reply', () {
    final asked = chat('Eric', 2);
    // groupThreadsFromDocs adds this, stamped now, for a reaction on a
    // message it never stored.
    final stub = WhatsAppDittoMessage(
        id: 'wamid.old',
        phoneNumberId: '',
        waId: 'Eric',
        from: 'business',
        body: '(message)',
        messageType: 'text',
        timestamp: now,
        outbound: true);
    final reply = WhatsAppDittoMessage(
        id: 'r1',
        phoneNumberId: 'shop',
        waId: 'Eric',
        from: 'shop',
        body: 'Yes',
        messageType: 'text',
        timestamp: now.subtract(const Duration(minutes: 1)),
        outbound: true);
    final waiting = waitingForReply([
      WhatsAppDittoThread(
          waId: 'Eric',
          displayName: 'Eric',
          messages: [...asked.messages, stub]),
      WhatsAppDittoThread(
          waId: 'Stub only', displayName: 'Stub only', messages: [stub]),
    ], now.add(const Duration(seconds: 1)));
    expect(waiting.map((t) => t.waId), ['Eric']);
    // The row shows the customer's message, not the stub.
    expect(waiting.single.lastPreview, 'Can you deliver this afternoon?');
    // A real reply still closes the chat.
    expect(
        waitingForReply([
          WhatsAppDittoThread(
              waId: 'Eric',
              displayName: 'Eric',
              messages: [...asked.messages, reply, stub]),
        ], now.add(const Duration(seconds: 1))),
        isEmpty);
  });
}
