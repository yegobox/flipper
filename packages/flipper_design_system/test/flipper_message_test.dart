import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => FlipperMessageLayout.reservedHeight.value = 0);

  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// A page with one button that runs [onShow] under a Scaffold.
  Future<void> pump(
    WidgetTester tester,
    void Function(BuildContext) onShow, {
    Size size = const Size(1440, 900),
    ThemeData? theme,
    double? panelWidth,
    VoidCallback? onPageTap,
  }) async {
    setSize(tester, size);
    final page = Scaffold(
      body: SizedBox.expand(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onPageTap,
              ),
            ),
            Builder(
              builder: (context) => TextButton(
                onPressed: () => onShow(context),
                child: const Text('show'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: panelWidth == null
            ? page
            : Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(width: panelWidth, child: page),
              ),
      ),
    );
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
  }

  Rect card(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(SnackBar),
      matching: find.byWidgetPredicate(
        (w) => w is Material && w.elevation == 8,
      ),
    ),
  );

  Color? surfaceOf(WidgetTester tester) => tester
      .widget<Material>(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.elevation == 8,
          ),
        ),
      )
      .color;

  Color? colorOf(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style?.color;

  for (final (tone, icon, titleColor) in [
    (
      FlipperMessageTone.success,
      Icons.check_circle_rounded,
      const Color(0xFF0B1220),
    ),
    (
      FlipperMessageTone.error,
      Icons.error_outline_rounded,
      const Color(0xFFB42318),
    ),
    (
      FlipperMessageTone.warning,
      Icons.warning_amber_rounded,
      const Color(0xFF98690A),
    ),
    (
      FlipperMessageTone.info,
      Icons.info_outline_rounded,
      const Color(0xFF0B1220),
    ),
  ]) {
    testWidgets('${tone.name} has its icon and ink on a white card', (
      tester,
    ) async {
      await pump(
        tester,
        (c) => showFlipperMessage(c, 'Title', detail: 'More', tone: tone),
      );
      expect(find.byIcon(icon), findsOneWidget);
      expect(find.text('More'), findsOneWidget);
      expect(colorOf(tester, 'Title'), titleColor);
      expect(surfaceOf(tester), const Color(0xFFFFFFFF));
    });
  }

  testWidgets('sits at the bottom left on a computer; the page beside it '
      'still takes taps', (tester) async {
    var taps = 0;
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'Saved'),
      onPageTap: () => taps++,
    );
    final rect = card(tester);
    expect(rect.left, 16);
    expect(rect.width, 380);
    expect(rect.bottom, 880);
    await tester.tapAt(Offset(1000, rect.center.dy));
    expect(taps, 1);
  });

  testWidgets('fills a phone minus the gaps', (tester) async {
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'Saved'),
      size: const Size(390, 844),
    );
    final rect = card(tester);
    expect(rect.left, 16);
    expect(rect.right, 374);
  });

  testWidgets('fits a Scaffold narrower than the window', (tester) async {
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'A long message ' * 12),
      panelWidth: 300,
    );
    expect(tester.takeException(), isNull);
    expect(card(tester).width, 268);
  });

  testWidgets('so does one shown through the messenger', (tester) async {
    await pump(
      tester,
      (c) => ScaffoldMessenger.of(c).showFlipperMessage('Saved'),
      panelWidth: 300,
    );
    expect(card(tester).width, 268);
  });

  testWidgets('opens above the cards that already hold the corner', (
    tester,
  ) async {
    FlipperMessageLayout.reservedHeight.value = 100;
    await pump(tester, (c) => showFlipperMessage(c, 'Saved'));
    expect(card(tester).bottom, 780);

    // It follows them while it shows.
    FlipperMessageLayout.reservedHeight.value = 200;
    await tester.pump();
    expect(card(tester).bottom, 680);
    FlipperMessageLayout.reservedHeight.value = 0;
    await tester.pump();
    expect(card(tester).bottom, 880);
  });

  testWidgets('a new message replaces the one on screen', (tester) async {
    var n = 0;
    await pump(tester, (c) => showFlipperMessage(c, 'Message ${++n}'));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    expect(find.text('Message 1'), findsNothing);
    expect(find.text('Message 2'), findsOneWidget);
  });

  testWidgets('messages waiting behind one that is closing never show', (
    tester,
  ) async {
    var n = 0;
    await pump(tester, (c) => showFlipperMessage(c, 'Message ${++n}'));
    // Two more before the first has finished closing.
    await tester.tap(find.text('show'));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    expect(find.text('Message 3'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(FlipperMessageCard), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a slow swipe over half the card closes it on a wide window', (
    tester,
  ) async {
    SnackBarClosedReason? reason;
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'Saved')!.closed.then((r) => reason = r),
      size: const Size(1920, 1000),
    );
    Future<void> swipe(double dx) async {
      await tester.timedDrag(
        find.text('Saved'),
        Offset(dx, 0),
        const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
    }

    await swipe(100);
    expect(card(tester).left, 16);
    await swipe(220);
    expect(find.text('Saved'), findsNothing);
    expect(reason, SnackBarClosedReason.swipe);
  });

  testWidgets('follows the window being resized', (tester) async {
    var taps = 0;
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'Saved'),
      onPageTap: () => taps++,
    );
    for (final (size, expected) in [
      (const Size(1000, 700), const Offset(396, 680)),
      (const Size(390, 844), const Offset(374, 832)),
      (const Size(1440, 900), const Offset(396, 880)),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(card(tester).left, 16);
      expect(card(tester).bottomRight, expected);
    }
    await tester.tapAt(Offset(420, card(tester).center.dy));
    expect(taps, 1);
  });

  testWidgets('the close button and an action both close it', (tester) async {
    var undone = 0;
    await pump(
      tester,
      (c) => showFlipperMessage(
        c,
        'Removed',
        actions: [
          FlipperMessageAction(
            key: const Key('undo'),
            label: 'Undo',
            onPressed: () => undone++,
          ),
        ],
      ),
    );
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Removed'), findsNothing);
    expect(undone, 0);

    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('undo')));
    await tester.pumpAndSettle();
    expect(undone, 1);
    expect(find.text('Removed'), findsNothing);
  });

  testWidgets('Delete is red and Cancel is plain', (tester) async {
    await pump(
      tester,
      (c) => showFlipperMessage(
        c,
        'Delete?',
        actions: const [
          FlipperMessageAction(
            label: 'Cancel',
            onPressed: null,
            kind: FlipperMessageActionKind.plain,
          ),
          FlipperMessageAction(
            label: 'Delete',
            onPressed: null,
            kind: FlipperMessageActionKind.danger,
          ),
        ],
      ),
    );
    FlipperButton button(String label) =>
        tester.widget(find.widgetWithText(FlipperButton, label));
    expect(button('Delete').color, const Color(0xFFB42318));
    expect(button('Cancel').color, const Color(0xFFE6ECF5));
    // Side by side on one row.
    expect(
      tester.getCenter(find.text('Cancel')).dy,
      tester.getCenter(find.text('Delete')).dy,
    );
  });

  testWidgets('goes away after its duration', (tester) async {
    await pump(
      tester,
      (c) =>
          showFlipperMessage(c, 'Brief', duration: const Duration(seconds: 2)),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Brief'), findsNothing);
  });

  testWidgets('is dark on a dark theme', (tester) async {
    await pump(
      tester,
      (c) => showFlipperMessage(c, 'Saved'),
      theme: ThemeData.dark(),
    );
    expect(surfaceOf(tester), const Color(0xFF1A202C));
    expect(colorOf(tester, 'Saved'), const Color(0xFFF7F9FE));
  });

  testWidgets('does nothing without a messenger', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    expect(showFlipperMessage(context, 'Nowhere'), isNull);
  });

  testWidgets('a kept messenger still shows it once the page is gone', (
    tester,
  ) async {
    setSize(tester, const Size(1440, 900));
    late BuildContext gone;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              gone = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final messenger = ScaffoldMessenger.of(gone);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('next'))),
    );
    expect(showFlipperMessage(gone, 'Lost'), isNull);
    messenger.showFlipperMessage('Done', lift: 40);
    await tester.pumpAndSettle();
    expect(find.text('Done'), findsOneWidget);
    expect(card(tester).bottom, 840);
  });

  testWidgets('the overlay card shows a spinner, an error and a disabled '
      'button', (tester) async {
    setSize(tester, const Size(1440, 900));
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            FlipperMessagePosition(
              child: FlipperMessageCard(
                title: 'Sending',
                error: 'Not sent',
                busy: true,
                onTap: () => taps++,
                actions: const [
                  FlipperMessageAction(label: 'Again', onPressed: null),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(colorOf(tester, 'Not sent'), const Color(0xFFB42318));
    final rect = tester.getRect(find.byType(FlipperMessageCard));
    expect(rect.left, 16);
    expect(rect.bottom, 880);
    await tester.tap(find.text('Sending'));
    expect(taps, 1);
  });

  testWidgets('the overlay card clears a phone\'s bottom bar', (tester) async {
    setSize(tester, const Size(390, 844));
    await tester.pumpWidget(
      const MaterialApp(
        home: Stack(
          children: [
            FlipperMessagePosition(child: FlipperMessageCard(title: 'Saved')),
          ],
        ),
      ),
    );
    final rect = tester.getRect(find.byType(FlipperMessageCard));
    expect(rect.width, 358);
    expect(rect.bottom, 764);
  });
}
