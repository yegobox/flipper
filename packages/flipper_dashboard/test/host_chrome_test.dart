import 'package:flipper_dashboard/widgets/host_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a page holds the host bar hidden only while it is open', (
    tester,
  ) async {
    final claims = HostChromeClaims();
    addTearDown(claims.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      HostChrome(
        claims: claims,
        child: MaterialApp(navigatorKey: navigator, home: const Text('POS')),
      ),
    );
    expect(claims.value, 0);

    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const HostChromeClaim(child: Text('WhatsApp')),
      ),
    );
    await tester.pumpAndSettle();
    expect(claims.value, 1);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(claims.value, 0);
  });

  testWidgets('without a host a claim changes nothing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: HostChromeClaim(child: Text('page'))),
    );
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('a claim released after the host is gone is ignored', (
    tester,
  ) async {
    final claims = HostChromeClaims();
    await tester.pumpWidget(
      HostChrome(
        claims: claims,
        child: const Directionality(
          textDirection: TextDirection.ltr,
          child: HostChromeClaim(child: Text('page')),
        ),
      ),
    );
    await tester.pump();
    expect(claims.value, 1);
    claims.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
