import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/core/analytics/analytics_provider.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flipper_web/features/dashboard/widgets/branch_selection_dialog.dart';
import 'package:flipper_web/models/user_profile.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/services/accounting_bootstrap_service.dart';
import 'package:flipper_web/repositories/user_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/books_message.dart';
import '../helpers/fake_product_analytics.dart';

class _Branches implements UserRepository {
  _Branches({this.fail = false});

  final bool fail;
  final updated = <Branch>[];

  @override
  Future<List<Branch>> getBranchesForBusiness(String businessId) async => [
    placeholderBranch(id: 'br-1', businessId: businessId),
  ];

  @override
  Future<void> updateBranch(Branch branch) async {
    if (fail) throw StateError('no sync');
    updated.add(branch);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReadyBootstrap extends AccountingBootstrapService {
  @override
  Future<BootstrapAccountingResult> ensureBusinessReady(String businessId) =>
      Future.value(
        const BootstrapAccountingResult(seeded: false, alreadyReady: true),
      );
}

void main() {
  group('Switch branch', () {
    Future<void> open(
      WidgetTester tester,
      _Branches branches, {
      bool business = true,
    }) async {
      final container = ProviderContainer(
        overrides: [userRepositoryProvider.overrideWithValue(branches)],
      );
      addTearDown(container.dispose);
      if (business) {
        container
            .read(selectedBusinessProvider.notifier)
            .set(placeholderBusiness('biz'));
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showBranchSelectionDialog(context, ref),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tapAndSettle(tester, find.text('open'));
    }

    testWidgets('without a business there is nothing to switch', (
      tester,
    ) async {
      await open(tester, _Branches(), business: false);
      expectMessage(
        tester,
        'No business selected',
        tone: FlipperMessageTone.warning,
      );
    });

    testWidgets('switching names the branch', (tester) async {
      final branches = _Branches();
      await open(tester, branches);
      await tapAndSettle(tester, find.byType(ListTile).first);
      expect(find.text('Switch Branch'), findsNothing);
      expect(branches.updated.last.active, isTrue);
      expect(find.textContaining('Switched to branch'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    });

    testWidgets('a switch that fails says why', (tester) async {
      await open(tester, _Branches(fail: true));
      await tapAndSettle(tester, find.byType(ListTile).first);
      expect(find.textContaining('no sync'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    });
  });

  testWidgets('a business that cannot be opened says so', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tenants = [
      Tenant(
        id: 't1',
        name: 'Owner',
        phoneNumber: '',
        email: '',
        imageUrl: '',
        permissions: const [],
        branches: const [],
        businesses: [placeholderBusiness('biz-1')],
        nfcEnabled: false,
        userId: 1,
        pin: 1,
        isDefault: true,
        type: 'owner',
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          productAnalyticsProvider.overrideWithValue(FakeProductAnalytics()),
          accountingBootstrapServiceProvider.overrideWithValue(
            _ReadyBootstrap(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: BusinessBranchSelector(
            userProfile: UserProfile(
              id: '1',
              phoneNumber: '',
              token: '',
              tenants: tenants,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final business = find.text(placeholderBusiness('biz-1').name);
    // The profile loses its tenant while the choice is being saved.
    tenants.clear();
    await tester.tap(business.first);
    await tester.pumpAndSettle();
    expectMessage(
      tester,
      booksEn.webBizCouldNotSet,
      tone: FlipperMessageTone.error,
    );
  });
}
