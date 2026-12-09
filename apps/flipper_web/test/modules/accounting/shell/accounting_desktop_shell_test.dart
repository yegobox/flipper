import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_desktop_shell.dart';
import 'package:flipper_web/modules/accounting/shell/desktop/accounting_topbar.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the desktop shell gives Books its popup menu theme', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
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
          home: const AccountingDesktopShell(),
        ),
      ),
    );
    await tester.pump();

    // Menus opened from inside the shell (the top bar's fiscal period and
    // bell, the bill date pickers) read this theme.
    final inside = tester.element(find.byType(AccountingTopbar));
    final actual = Theme.of(inside).popupMenuTheme;
    // The tokens build a fresh theme on every read, so its state-resolved
    // parts are compared by what they resolve to.
    final expected = AccountingTokens.popupMenuTheme;
    expect(actual.color, expected.color);
    expect(actual.surfaceTintColor, expected.surfaceTintColor);
    expect(actual.shadowColor, expected.shadowColor);
    expect(actual.elevation, expected.elevation);
    expect(actual.shape, expected.shape);
    expect(actual.menuPadding, expected.menuPadding);
    expect(actual.textStyle, expected.textStyle);
    for (final states in [
      <WidgetState>{},
      {WidgetState.disabled},
    ]) {
      expect(
        actual.labelTextStyle?.resolve(states),
        expected.labelTextStyle?.resolve(states),
      );
      expect(
        actual.mouseCursor?.resolve(states),
        expected.mouseCursor?.resolve(states),
      );
    }
  });
}
