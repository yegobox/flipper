import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/features/apps/app_downloads_fab.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flipper_web/features/module_launcher/app_launcher_tour.dart';
import 'package:flipper_web/modules/accounting/accounting_module.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_desktop_shell.dart';
import 'package:flipper_web/modules/accounting/shell/mobile/accounting_mobile_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> openBooks(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          selectedBusinessRestoreProvider.overrideWith((ref) async {}),
          accountingCoaBootstrapProvider.overrideWith((ref) async {}),
          accountingJournalReplicationProvider.overrideWith((ref) async {}),
          accountingViewProvider.overrideWith((ref) => AccountingView.roles),
          accountingPeriodLabelProvider.overrideWithValue('Oct 2026'),
          accountingFiscalYearLabelProvider.overrideWithValue('FY 2026'),
          accountingCurrencyProvider.overrideWithValue('RWF'),
          accountingUserNameProvider.overrideWithValue('Owner'),
          accountingUserRoleProvider.overrideWithValue('Admin'),
          pendingCountProvider.overrideWithValue(0),
          accountingTeamProvider.overrideWithValue(const []),
        ],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: const AccountingModuleScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('once restored, Books opens inside the launcher tour', (
    tester,
  ) async {
    await openBooks(tester, const Size(1440, 900));

    expect(find.byType(AccountingDesktopShell), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(AccountingDesktopShell),
        matching: find.byType(AppLauncherTour),
      ),
      findsOneWidget,
    );
    // Off the web the tour adds nothing: no overlay, ever.
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('app-launcher-tour-card')), findsNothing);
  });

  testWidgets('on a phone, "Get the apps" floats over all of Books', (
    tester,
  ) async {
    await openBooks(tester, const Size(400, 800));

    expect(
      find.ancestor(
        of: find.byType(AccountingMobileShell),
        matching: find.byType(AppDownloadsFab),
      ),
      findsOneWidget,
    );
  });
}
