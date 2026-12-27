import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_host.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_sidebar.dart';
import 'package:flipper_web/modules/accounting/views/mobile/mobile_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../helpers/books_message.dart';

/// [child] as the web shows it, or inside another app when [hosted].
Widget _books(Widget child, {required bool hosted}) =>
    hosted ? AppLauncherHost(onOpenLauncher: () {}, child: child) : child;

/// The sign-in and the business belong to the app Books runs in: only Books on
/// the web may sign out or switch business.
void main() {
  for (final hosted in [false, true]) {
    final where = hosted ? 'inside another app' : 'on the web';
    final offered = hosted ? findsNothing : findsOneWidget;

    testWidgets('$where, the account menu: Sign out', (tester) async {
      await pumpBooks(
        tester,
        _books(
          const SizedBox(width: 260, child: AccountingAccountFooter()),
          hosted: hosted,
        ),
      );
      await tapAndSettle(tester, find.byType(AccountingAccountFooter));
      expect(find.text(booksEn.booksRefreshFromCloud), findsOneWidget);
      expect(find.text(booksEn.signOut), offered);
    });

    testWidgets('$where, the phone\'s More tab: Sign out', (tester) async {
      await pumpBooks(
        tester,
        _books(const AccountingMoreTab(), hosted: hosted),
        size: const Size(400, 1600),
      );
      await tester.scrollUntilVisible(find.text('Open desktop workspace'), 200);
      expect(find.text('Refresh from cloud'), findsOneWidget);
      expect(find.text('Sign out'), offered);
      if (hosted) return;
      await tapAndSettle(tester, find.text('Sign out'));
      expect(find.text(booksEn.booksSignOutTitle), findsOneWidget);
      await tapAndSettle(tester, find.text(booksEn.cancel));
      expect(find.text(booksEn.booksSignOutTitle), findsNothing);
    });

    testWidgets('$where, the sidebar: switching business', (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Material(child: AccountingSidebar()),
          ),
          GoRoute(
            path: '/businesses',
            name: AppRoute.businessSelection.name,
            builder: (_, _) => const Text('choose a business'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await pumpBooks(
        tester,
        _books(Router<Object>.withConfig(config: router), hosted: hosted),
        overrides: [
          pendingCountProvider.overrideWithValue(0),
          accountingFiscalYearLabelProvider.overrideWithValue('FY 2026'),
        ],
      );
      expect(find.byIcon(Icons.expand_more), offered);
      await tapAndSettle(tester, find.text('FY 2026 · RWF'));
      expect(find.text('choose a business'), offered);
    });
  }
}
