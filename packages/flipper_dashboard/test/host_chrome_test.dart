import 'package:flipper_dashboard/widgets/host_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('inside a host, the button leaves for the host', (tester) async {
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: HostChrome(
          exitLabel: 'Books',
          onExit: () => exits++,
          child: const Scaffold(body: Row(children: [HostExitButton()])),
        ),
      ),
    );

    expect(find.text('Books'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pos-web-back-to-books')));
    expect(exits, 1);
  });

  testWidgets('a nested app under the host still sees it', (tester) async {
    // The web POS runs its own MaterialApp.router below the host.
    var exits = 0;
    await tester.pumpWidget(
      HostChrome(
        exitLabel: 'Books',
        onExit: () => exits++,
        child: const MaterialApp(
          home: Scaffold(body: Row(children: [HostExitButton()])),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('pos-web-back-to-books')));
    expect(exits, 1);
  });

  testWidgets('native apps have no host and show nothing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Row(children: [HostExitButton()])),
      ),
    );

    expect(find.byKey(const Key('pos-web-back-to-books')), findsNothing);
  });
}
