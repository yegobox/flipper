// Every POS surface Books on the web can show keeps "← Books": the lock
// screens, the phone-width header, the loading spinner, and the desktop top
// bar at its narrowest without overflowing.
//
// flutter test test/host_exit_surfaces_test.dart --dart-define=FLUTTER_TEST_ENV=true

import 'package:flipper_dashboard/features/bar_mode/providers/bar_mode_providers.dart';

import 'dart:async';

import 'package:flipper_dashboard/features/bar_mode/screens/bar_lock_desktop.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_lock_desktop.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_dashboard/logout/pos_user_switch_lock_provider.dart';
import 'package:flipper_dashboard/logout/pos_user_switch_lock_screen.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/web/pos_web_entry.dart';
import 'package:flipper_dashboard/widgets/dashboard_mobile_app_bar_leading.dart';
import 'package:flipper_dashboard/widgets/host_chrome.dart';
import 'package:flipper_dashboard/widgets/pos_desktop_top_leading.dart';
import 'package:flipper_dashboard/widgets/unified_top_bar.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/models/bar_table.dart';
import 'package:flipper_models/providers/active_branch_provider.dart';
import 'package:flipper_models/providers/ditto_presence_provider.dart';
import 'package:flipper_models/providers/notice_provider.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_models/sync/utils/service_mode_access.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/branch.model.dart';
import 'package:supabase_models/brick/models/inventory_request.model.dart';
import 'package:supabase_models/brick/models/notice.model.dart';
import 'package:supabase_models/brick/models/tenant.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

const _exit = Key('pos-web-back-to-books');

class _NoStockRequests extends StockRequests {
  @override
  Stream<List<InventoryRequest>> build({
    required String status,
    String? search,
  }) => Stream.value(const []);
}

Widget _app(Widget home, {required bool hosted, VoidCallback? onExit}) {
  final app = ProviderScope(
    overrides: [
      barStaffProvider.overrideWith((ref) async => <Tenant>[]),
      serviceModeGrantsProvider.overrideWith(
        (ref) async => const ServiceModeGrants(),
      ),
      barTablesProvider.overrideWith((ref) => Stream.value(<BarTable>[])),
    ],
    child: MaterialApp(
      localizationsDelegates: FlipperLocalizationDelegates.delegates,
      supportedLocales: FlipperLocalizationDelegates.supportedLocales,
      home: Scaffold(body: home),
    ),
  );
  return hosted
      ? HostChrome(exitLabel: 'Books', onExit: onExit ?? () {}, child: app)
      : app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> desktop(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 912));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  group('lock screens', () {
    for (final (name, screen) in [
      ('Bar', const BarLockDesktopScreen()),
      ('Hotel', const HotelLockDesktopScreen()),
    ]) {
      testWidgets('$name lock leaves for Books inside the host', (
        tester,
      ) async {
        await desktop(tester);
        var exits = 0;
        await tester.pumpWidget(
          _app(screen, hosted: true, onExit: () => exits++),
        );
        await tester.pump();

        await tester.tap(find.byKey(_exit));
        expect(exits, 1);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$name lock has no exit in the native app', (tester) async {
        await desktop(tester);
        await tester.pumpWidget(_app(screen, hosted: false));
        await tester.pump();

        expect(find.byKey(_exit), findsNothing);
      });
    }
  });

  group('switch-user lock', () {
    // Account → Switch user hides the whole dashboard, headers included.
    final states = <(String, Future<List<Tenant>> Function())>[
      ('loading', () => Completer<List<Tenant>>().future),
      ('staff load error', () => Future.error(StateError('offline'))),
      (
        'roster',
        () async => [Tenant(id: 't-b', name: 'Cashier B', userId: 'user-b')],
      ),
    ];

    Future<ProviderContainer> pumpLock(
      WidgetTester tester, {
      required Size size,
      required Future<List<Tenant>> Function() staff,
      required bool hosted,
      VoidCallback? onExit,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          posUserSwitchLockProvider.overrideWith((ref) => true),
          barStaffProvider.overrideWith((ref) => staff()),
        ],
      );
      addTearDown(container.dispose);
      final app = UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(body: PosUserSwitchGate(child: Text('POS_VISIBLE'))),
        ),
      );
      await tester.pumpWidget(
        hosted
            ? HostChrome(
                exitLabel: 'Books',
                onExit: onExit ?? () {},
                child: app,
              )
            : app,
      );
      await tester.pump();
      await tester.pump();
      return container;
    }

    for (final (layout, size) in [
      ('desktop', const Size(1440, 900)),
      ('mobile', const Size(390, 844)),
    ]) {
      for (final (state, staff) in states) {
        testWidgets('$layout $state leaves for Books, still locked', (
          tester,
        ) async {
          var exits = 0;
          final container = await pumpLock(
            tester,
            size: size,
            staff: staff,
            hosted: true,
            onExit: () => exits++,
          );
          expect(find.byType(PosUserSwitchLockScreen), findsOneWidget);

          await tester.tap(find.byKey(_exit));
          await tester.pump();
          expect(exits, 1);
          expect(container.read(posUserSwitchLockProvider), isTrue);
          expect(find.text('POS_VISIBLE'), findsNothing);
          expect(tester.takeException(), isNull);
        });

        testWidgets('$layout $state has no exit in the native app', (
          tester,
        ) async {
          await pumpLock(tester, size: size, staff: staff, hosted: false);

          expect(find.byType(PosUserSwitchLockScreen), findsOneWidget);
          expect(find.byKey(_exit), findsNothing);
        });
      }
    }
  });

  group('phone-width POS header', () {
    testWidgets('leaves for Books inside the host', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var exits = 0;
      await tester.pumpWidget(
        _app(
          Row(
            children: [
              DashboardMobileAppBarLeading(onOpenDrawer: () {}),
              const Spacer(),
            ],
          ),
          hosted: true,
          onExit: () => exits++,
        ),
      );

      await tester.tap(find.byKey(_exit));
      expect(exits, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('has no exit in the native app', (tester) async {
      await tester.pumpWidget(
        _app(DashboardMobileAppBarLeading(onOpenDrawer: () {}), hosted: false),
      );

      expect(find.byKey(_exit), findsNothing);
    });
  });

  testWidgets('the loading spinner offers "← Books"', (tester) async {
    var exits = 0;
    await tester.pumpWidget(
      _app(const PosWebLoading(), hosted: true, onExit: () => exits++),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byKey(_exit));
    expect(exits, 1);
  });

  group('desktop top bar inside the host', () {
    setUp(() async {
      await getIt.reset();
      final box = MockBox();
      getIt.registerSingleton<LocalStorage>(box);
      when(() => box.getUserId()).thenReturn('user-a');
      // Capped by the account chip at 18% of the width: the longest it gets.
      when(
        () => box.getUserName(),
      ).thenReturn('Alexandrina Mukamurenzi Uwimana Nyiraneza');
      when(() => box.getUserPhone()).thenReturn(null);
      when(() => box.getBranchId()).thenReturn('branch-1');
      when(() => box.getBusinessId()).thenReturn('biz-1');
      when(() => box.readString(key: any(named: 'key'))).thenReturn(null);
      when(() => box.readBool(key: any(named: 'key'))).thenReturn(null);
      // Not proforma, not training: the Import & Purchase button shows.
      when(() => box.isProformaMode()).thenReturn(false);
      when(() => box.isTrainingMode()).thenReturn(false);
      when(
        () => box.onProformaModeChanged,
      ).thenAnswer((_) => const Stream.empty());
      when(
        () => box.onTrainingModeChanged,
      ).thenAnswer((_) => const Stream.empty());
    });

    tearDown(() async => getIt.reset());

    // "Ibaruramari" (rw) and "Comptabilité" (fr) are twice as long as
    // "Books": its label gives way once the title has shrunk to nothing.
    for (final label in ['Books', 'Ibaruramari']) {
      testWidgets('fits at 600px with a long name, the import button and '
          '"$label"', (tester) async {
        // Tall enough to count as a tablet, so the import button shows.
        tester.view.physicalSize = const Size(600, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var exits = 0;
        final branch = Branch(
          id: 'branch-1',
          name: 'Kigali Heights Main Branch',
          businessId: 'biz-1',
        );

        await tester.pumpWidget(
          HostChrome(
            exitLabel: label,
            onExit: () => exits++,
            child: ProviderScope(
              overrides: [
                activeBranchProvider.overrideWith(
                  (ref) => Stream.value(branch),
                ),
                posUserSwitchLockProvider.overrideWith((ref) => false),
                onlineShopAvailableProvider.overrideWithValue(false),
                stockRequestsProvider(
                  status: RequestStatus.pending,
                ).overrideWith(_NoStockRequests.new),
                noticesProvider.overrideWith((ref) async => <Notice>[]),
                dittoPresenceProvider.overrideWith((ref) => Stream.value(null)),
              ],
              child: MaterialApp(
                localizationsDelegates: FlipperLocalizationDelegates.delegates,
                supportedLocales: FlipperLocalizationDelegates.supportedLocales,
                // The shell's header row: logo column, then the top bar.
                home: const Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      height: 56,
                      child: Row(
                        children: [
                          SizedBox(width: PosTokens.sideMenuWidth),
                          Expanded(child: UnifiedTopBar()),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(_exit), findsOneWidget);
        expect(find.byKey(const Key('import_purchase_ribbon')), findsOneWidget);
        expect(find.byType(PosDesktopTopLeading), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'the top bar overflowed at 600px inside Books',
        );
        await tester.tap(find.byKey(_exit));
        expect(exits, 1);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(minutes: 1));
      });
    }
  });
}
