import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageCard;
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The app mounts the overlay host once at the root, outside MaterialApp.
Widget host() => OverlaySupport.global(
  child: const MaterialApp(home: Scaffold(body: SizedBox.expand())),
);

void main() {
  testWidgets('toast shows the message, then removes it after its duration', (
    tester,
  ) async {
    await tester.pumpWidget(host());

    toast('Saved', duration: const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Saved'), findsOneWidget);

    // Hold for the duration, then fade out. Step the clock so the fade-out
    // animation gets its frames (one 2 s jump skips them).
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('the close button dismisses it; a newer toast replaces it', (
    tester,
  ) async {
    await tester.pumpWidget(host());

    toast('First', duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    toast('Second', duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    // Their own timers still run out.
    await tester.pump(const Duration(seconds: 31));
  });

  testWidgets('a toast with no duration is never shown', (tester) async {
    await tester.pumpWidget(host());

    toast('Never', duration: Duration.zero);
    await tester.pumpAndSettle();
    expect(find.text('Never'), findsNothing);
  });

  testWidgets('showSimpleNotification is the message card, until dismissed', (
    tester,
  ) async {
    await tester.pumpWidget(host());

    final entry = showSimpleNotification(
      'Sync failed',
      detail: 'No network',
      tone: FlipperMessageTone.error,
      autoDismiss: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('Sync failed'), findsOneWidget);
    expect(find.text('No network'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    // The 800x600 test window is a computer: bottom left.
    final card = tester.getRect(find.byType(FlipperMessageCard));
    expect(card.left, 16);
    expect(card.bottom, 580);

    entry.dismiss();
    await tester.pumpAndSettle();
    expect(find.text('Sync failed'), findsNothing);
  });

  testWidgets(
    'dismissing before the entry mounts, then removing it, stops scheduling '
    'frames',
    (tester) async {
      await tester.pumpWidget(host());

      final entry = showSimpleNotification('Gone', autoDismiss: false);
      // Not mounted yet: the animated dismiss waits for a frame...
      entry.dismiss();
      // ...but the entry is removed before that frame.
      entry.dismiss(animate: false);

      await tester.pump();
      await tester.pump();
      expect(find.text('Gone'), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
  );
}
