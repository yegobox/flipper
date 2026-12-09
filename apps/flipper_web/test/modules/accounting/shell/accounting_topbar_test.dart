import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search.dart';
import 'package:flipper_web/modules/accounting/data/accounting_search_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_topbar.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

AccountingContact _contact(String id, String name) => AccountingContact(
  id: id,
  name: name,
  contact: '',
  phone: '',
  email: '',
  tin: '',
  since: '',
  terms: '',
  balance: 0,
  uuid: 'uuid-$id',
);

Future<void> _pump(
  WidgetTester tester, {
  VoidCallback? onOpenLauncher,
  bool booksTheme = false,
}) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  Widget topbar = const AccountingTopbar();
  if (onOpenLauncher != null) {
    topbar = AppLauncherHost(onOpenLauncher: onOpenLauncher, child: topbar);
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountingPeriodLabelProvider.overrideWithValue('Oct 2026'),
        pendingCountProvider.overrideWithValue(0),
        // What the top-bar search looks through.
        accountingCoaProvider.overrideWithValue(const [
          Account(
            code: '1025',
            name: 'Acme Bank',
            type: AccountType.asset,
            sub: 'Bank accounts',
            normal: AccountNormal.debit,
            bal: 0,
          ),
        ]),
        accountingJournalProvider.overrideWithValue(const [
          JournalEntry(
            id: 'JE-8',
            date: '2026-10-01',
            memo: 'Water',
            ref: 'R8',
            status: JournalStatus.posted,
            src: 'Manual',
            lines: [],
            uuid: 'je-uuid-8',
          ),
          JournalEntry(
            id: 'JE-9',
            date: '2026-10-02',
            memo: 'Office rent',
            ref: 'R9',
            status: JournalStatus.posted,
            src: 'Manual',
            lines: [JournalLine(ac: '1025', cr: 10)],
            uuid: 'je-uuid-9',
          ),
        ]),
        // Searched only once something else has loaded them.
        accountingCustomersProvider.overrideWithValue([
          _contact('C-1', 'Mariko'),
        ]),
        accountingSuppliersProvider.overrideWithValue([
          _contact('S-1', 'Zuri Ltd'),
        ]),
        accountingInvoicesProvider.overrideWithValue(const [
          AccountingDocument(
            id: 'INV-7',
            who: 'Globex',
            date: '2026-10-03',
            due: '2026-10-31',
            status: DocStatus.draft,
            lines: [],
            uuid: 'inv-uuid-7',
          ),
        ]),
        accountingBillsProvider.overrideWithValue(const [
          AccountingDocument(
            id: 'BILL-4',
            who: 'Initech',
            date: '2026-10-04',
            due: '2026-10-31',
            status: DocStatus.sent,
            lines: [],
            uuid: 'bill-uuid-4',
          ),
        ]),
      ],
      child: MaterialApp(
        // The desktop shell gives Books' menus this theme.
        theme: booksTheme
            ? ThemeData(popupMenuTheme: AccountingTokens.popupMenuTheme)
            : null,
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(body: topbar),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('inside the native app the Apps button opens the host launcher', (
    tester,
  ) async {
    var opened = 0;
    await _pump(tester, onOpenLauncher: () => opened++);

    await tester.tap(find.byKey(const Key('books-topbar-apps')));
    await tester.pumpAndSettle();

    expect(opened, 1);
    // The web sheet must not open on top of the host's.
    expect(find.text('POS'), findsNothing);
  });

  testWidgets('on the web the Apps button opens the apps sheet with POS', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    expect(
      tester.getSemantics(find.bySemanticsLabel('All apps')),
      containsSemantics(label: 'All apps', isButton: true),
    );
    semantics.dispose();

    await tester.tap(find.byKey(const Key('books-topbar-apps')));
    await tester.pumpAndSettle();

    expect(find.text('POS'), findsOneWidget);
  });

  group('Books popup menu theme', () {
    Future<TestGesture> hover(WidgetTester tester, Finder target) async {
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 1,
      );
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(target));
      await tester.pump();
      return gesture;
    }

    MouseCursor? activeCursor() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);

    testWidgets('the fiscal-period menu opens 44 px below the button top, '
        'as before the theme', (tester) async {
      await _pump(tester, booksTheme: true);
      final button = find.byType(PopupMenuButton<DateTime>);
      final buttonTop = tester.getTopLeft(button).dy;

      await tester.tap(button);
      await tester.pumpAndSettle();

      // The first row (the year header) sits under the menu's top padding.
      final firstRowTop = tester
          .getTopLeft(find.byType(PopupMenuItem<DateTime>).first)
          .dy;
      final menuPadding = AccountingTokens.popupMenuTheme.menuPadding!;
      expect(firstRowTop - menuPadding.vertical / 2, buttonTop + 44);

      // A month is a live choice: full ink and the click cursor.
      final month = find.byType(PopupMenuItem<DateTime>).at(1);
      final style = DefaultTextStyle.of(
        tester.element(find.descendant(of: month, matching: find.byType(Text))),
      ).style;
      expect(style.color, AccountingTokens.ink1);
      await hover(tester, month);
      expect(activeCursor(), SystemMouseCursors.click);
    });

    testWidgets('an empty bell menu dims its disabled row and shows no '
        'click cursor over it', (tester) async {
      await _pump(tester, booksTheme: true);
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();

      final empty = find.text('No new notifications');
      expect(empty, findsOneWidget);
      final style = DefaultTextStyle.of(tester.element(empty)).style;
      expect(style.color, AccountingTokens.ink1.withValues(alpha: 0.38));

      await hover(tester, empty);
      expect(activeCursor(), SystemMouseCursors.basic);
    });
  });

  group('top-bar search', () {
    const debounce = Duration(milliseconds: 300);
    final field = find.descendant(
      of: find.byType(AccountingTopbar),
      matching: find.byType(TextField),
    );

    ProviderContainer container(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byType(AccountingTopbar)),
        );

    testWidgets('typing shows matches after the debounce; a pick opens it', (
      tester,
    ) async {
      await _pump(tester);
      final c = container(tester);

      await tester.enterText(field, 'globex');
      await tester.pump();
      expect(find.text('INV-7 · Globex'), findsNothing);
      await tester.pump(debounce);
      expect(find.text('INV-7 · Globex'), findsOneWidget);

      await tester.tap(find.text('INV-7 · Globex'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.invoices);
      expect(c.read(accountingFocusProvider)?.key, 'inv-uuid-7');
      expect(
        c.read(accountingFocusProvider)?.kind,
        AccountingSearchKind.invoice,
      );
      // The field clears and the dropdown closes.
      expect(find.text('INV-7 · Globex'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    });

    testWidgets('a bill opens Bills and an account opens its ledger', (
      tester,
    ) async {
      await _pump(tester);
      final c = container(tester);

      await tester.enterText(field, 'initech');
      await tester.pump(debounce);
      await tester.tap(find.text('BILL-4 · Initech'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.bills);
      expect(c.read(accountingFocusProvider)?.key, 'bill-uuid-4');

      c.read(accountingFocusProvider.notifier).state = null;
      await tester.enterText(field, 'acme');
      await tester.pump(debounce);
      await tester.tap(find.text('1025 · Acme Bank'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.ledger);
      expect(c.read(ledgerAccountCodeProvider), '1025');
      // An account has its own view; no list row to point at.
      expect(c.read(accountingFocusProvider), isNull);
    });

    testWidgets('customers and suppliers open their lists once loaded', (
      tester,
    ) async {
      await _pump(tester);
      final c = container(tester);

      // Nothing has loaded the contacts yet: search does not start them.
      await tester.enterText(field, 'zuri');
      await tester.pump(debounce);
      expect(find.textContaining('Zuri Ltd'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      c.read(accountingCustomersProvider);
      c.read(accountingSuppliersProvider);
      await tester.enterText(field, 'zur');
      await tester.pump(debounce);
      await tester.tap(find.textContaining('Zuri Ltd'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.suppliers);
      expect(c.read(accountingFocusProvider)?.key, 'uuid-S-1');

      await tester.enterText(field, 'mariko');
      await tester.pump(debounce);
      await tester.tap(find.textContaining('Mariko'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.customers);
      expect(c.read(accountingFocusProvider)?.key, 'uuid-C-1');
    });

    testWidgets('an entry posted to the open ledger stays in the ledger; '
        'any other entry opens the Journal', (tester) async {
      await _pump(tester);
      final c = container(tester);
      c.read(accountingViewProvider.notifier).state = AccountingView.ledger;
      c.read(ledgerAccountCodeProvider.notifier).state = '1025';

      await tester.enterText(field, 'rent');
      await tester.pump(debounce);
      await tester.tap(find.textContaining('Office rent'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.ledger);
      expect(c.read(accountingFocusProvider)?.key, 'je-uuid-9');

      // The same entry with another account open goes to the Journal.
      c.read(ledgerAccountCodeProvider.notifier).state = '1010';
      await tester.enterText(field, 'rent');
      await tester.pump(debounce);
      await tester.tap(find.textContaining('Office rent'));
      await tester.pump();
      expect(c.read(accountingViewProvider), AccountingView.journal);
    });

    testWidgets('no match says so; a tap outside closes the dropdown', (
      tester,
    ) async {
      await _pump(tester);

      await tester.enterText(field, 'zzzz');
      await tester.pump(debounce);
      expect(find.text('No matches'), findsOneWidget);

      await tester.tapAt(const Offset(700, 600));
      await tester.pump();
      expect(find.text('No matches'), findsNothing);
      // Closing keeps what was typed.
      expect(tester.widget<TextField>(field).controller!.text, 'zzzz');
    });

    testWidgets('clearing below two characters closes at once', (tester) async {
      await _pump(tester);

      await tester.enterText(field, 'globex');
      await tester.pump(debounce);
      expect(find.text('INV-7 · Globex'), findsOneWidget);

      await tester.enterText(field, 'g');
      await tester.pump();
      expect(find.text('INV-7 · Globex'), findsNothing);
      expect(container(tester).read(accountingSearchQueryProvider), isEmpty);
    });

    testWidgets('Escape closes the open dropdown', (tester) async {
      await _pump(tester);

      await tester.enterText(field, 'globex');
      await tester.pump(debounce);
      expect(find.text('INV-7 · Globex'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('INV-7 · Globex'), findsNothing);
    });

    testWidgets('Escape during the debounce cancels the pending search', (
      tester,
    ) async {
      await _pump(tester);

      await tester.enterText(field, 'globex');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(debounce);

      expect(find.text('INV-7 · Globex'), findsNothing);
      expect(find.text('No matches'), findsNothing);
    });

    testWidgets('Enter opens what was submitted, not the debounced query', (
      tester,
    ) async {
      await _pump(tester);
      final c = container(tester);

      await tester.enterText(field, 'acme');
      await tester.pump(debounce);
      expect(find.text('1025 · Acme Bank'), findsOneWidget);

      // Replace the query and press Enter before its debounce runs.
      await tester.enterText(field, 'rent');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      expect(c.read(accountingViewProvider), AccountingView.journal);
      expect(c.read(accountingFocusProvider)?.key, 'je-uuid-9');
      expect(c.read(ledgerAccountCodeProvider), isNot('1025'));
      await tester.pump(debounce);
    });

    testWidgets('Enter before the first debounce still opens the match', (
      tester,
    ) async {
      await _pump(tester);
      final c = container(tester);

      await tester.enterText(field, 'globex');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      expect(c.read(accountingViewProvider), AccountingView.invoices);
      expect(c.read(accountingFocusProvider)?.key, 'inv-uuid-7');
      await tester.pump(debounce);
      // The cancelled timer never opens the dropdown afterwards.
      expect(find.text('INV-7 · Globex'), findsNothing);
    });

    testWidgets('Enter with no match does nothing', (tester) async {
      await _pump(tester);
      final c = container(tester);
      final before = c.read(accountingViewProvider);

      await tester.enterText(field, 'zzzz');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(debounce);

      expect(c.read(accountingViewProvider), before);
      expect(c.read(accountingFocusProvider), isNull);
    });

    testWidgets('Ctrl+K focuses the field and selects its text', (
      tester,
    ) async {
      await _pump(tester);
      await tester.enterText(field, 'zz');
      await tester.pump(debounce);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      final controller = tester.widget<TextField>(field).controller!;
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentOffset, 2);
    });
  });
}
