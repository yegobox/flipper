import 'package:flipper_dashboard/widgets/adaptive_dashboard_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Play adaptive quality Tier 3 (foldables, April 2027): the dashboard fills
// the screen, keeps clear of the system bars and loses nothing on a fold.

const _closed = Size(412, 915); // folded outer screen
const _open = Size(673, 841); // unfolded inner screen, portrait
const _bars = EdgeInsets.only(top: 24, bottom: 48);

/// Pumps the shell at [size] with Android-style system bars. The text field
/// stands in for the dashboard's search: its controller lives above the
/// switch, as `DashboardLayout` keeps it.
Future<void> _pump(
  WidgetTester tester,
  Size size,
  TextEditingController search,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = FakeViewPadding(top: _bars.top, bottom: _bars.bottom);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AdaptiveDashboardShell(
          mobile: (_) => Column(
            children: [
              const Text('mobile'),
              TextField(controller: search),
            ],
          ),
          desktop: (_) => Column(
            key: const Key('desktop-shell'),
            children: [
              const Text('desktop'),
              TextField(controller: search),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('a fold switches layouts and keeps the search text', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final search = TextEditingController(text: 'sugar');
    addTearDown(search.dispose);

    await _pump(tester, _closed, search);
    expect(find.text('mobile'), findsOneWidget);

    await _pump(tester, _open, search);
    expect(find.text('desktop'), findsOneWidget);
    expect(find.text('sugar'), findsOneWidget);

    await _pump(tester, _closed, search);
    expect(find.text('mobile'), findsOneWidget);
    expect(find.text('sugar'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('600dp is the first desktop width', (tester) async {
    addTearDown(tester.view.reset);
    final search = TextEditingController();
    addTearDown(search.dispose);

    await _pump(tester, const Size(599, 900), search);
    expect(find.text('mobile'), findsOneWidget);

    await _pump(tester, const Size(600, 900), search);
    expect(find.text('desktop'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on Android the desktop shell stays clear of the system bars', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final search = TextEditingController();
    addTearDown(search.dispose);

    await _pump(tester, _open, search);
    final shell = tester.getRect(find.byKey(const Key('desktop-shell')));
    expect(shell.top, _bars.top);
    expect(shell.bottom, _open.height - _bars.bottom);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on Windows the desktop shell is unchanged', (tester) async {
    addTearDown(tester.view.reset);
    final search = TextEditingController();
    addTearDown(search.dispose);

    await _pump(tester, const Size(1280, 800), search);
    expect(find.byType(SafeArea), findsNothing);
    expect(tester.getRect(find.byKey(const Key('desktop-shell'))).top, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
