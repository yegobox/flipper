import 'package:flipper_dashboard/features/bar_mode/bar_mode_host.dart';
import 'package:flipper_dashboard/features/bar_mode/providers/bar_mode_providers.dart';
import 'package:flipper_dashboard/features/hotel_mode/hotel_mode_host.dart';
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/service_mode_canvas.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/sync/utils/service_mode_access.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked/stacked.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/features/service_mode_host_toast_test.dart
//
// Bar and Hotel pass their message on one path for a computer and another for
// a phone; losing either would drop the messages there without a trace.

/// No branch: the hosts then leave branch settings, rooms and RRA alone.
class _Box extends Fake implements LocalStorage {
  @override
  String? getUserId() => null;

  @override
  String? getBusinessId() => null;

  @override
  String? getBranchId() => null;

  @override
  bool? readBool({required String key}) => null;

  @override
  String? readString({required String key}) => null;
}

class _RouterService extends Mock implements RouterService {}

class _Router extends Mock implements RootStackRouter {}

class _Page extends Mock implements RouteData {}

void main() {
  setUp(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_Box());
    // A phone host checks the route it is on; on a page that is no mode's
    // shell it stays there.
    final page = _Page();
    when(() => page.name).thenReturn('AnotherPage');
    final router = _Router();
    when(() => router.current).thenReturn(page);
    final service = _RouterService();
    when(() => service.router).thenReturn(router);
    getIt.registerSingleton<RouterService>(service);
  });
  tearDown(() => getIt.reset());

  final hosts =
      <
        String,
        (
          Widget host,
          void Function(ProviderContainer) show,
          String? Function(ProviderContainer) message,
        )
      >{
        'Bar': (
          const BarModeHost(),
          (c) => c.read(barModeProvider.notifier).showToast('Tab saved'),
          (c) => c.read(barModeProvider).toastMessage,
        ),
        'Hotel': (
          const HotelModeHost(),
          (c) => c.read(hotelModeProvider.notifier).showToast('Tab saved'),
          (c) => c.read(hotelModeProvider).toastMessage,
        ),
      };

  for (final MapEntry(key: name, value: (host, show, message))
      in hosts.entries) {
    for (final (size, canvases) in [
      (const Size(1920, 1000), findsOneWidget),
      (const Size(390, 844), findsNothing),
    ]) {
      testWidgets('$name at ${size.width.toInt()} px shows its message and '
          'clears it', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              barStaffProvider.overrideWith((ref) async => []),
              serviceModeGrantsProvider.overrideWith(
                (ref) async => const ServiceModeGrants(),
              ),
              barTablesProvider.overrideWith((ref) => Stream.value([])),
              hotelRoomsProvider.overrideWith((ref) => Stream.value([])),
              hotelStaysProvider.overrideWith((ref) => Stream.value([])),
            ],
            child: MaterialApp(
              localizationsDelegates: FlipperLocalizationDelegates.delegates,
              supportedLocales: FlipperLocalizationDelegates.supportedLocales,
              home: host,
            ),
          ),
        );
        // Not pumpAndSettle: a lock screen's clock keeps ticking.
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(ServiceModeCanvas), canvases);
        expect(find.byType(FlipperMessageCard), findsNothing);

        final container = ProviderScope.containerOf(
          tester.element(find.byWidget(host)),
        );
        show(container);
        await tester.pump();
        expect(find.text('Tab saved'), findsOneWidget);
        expect(find.byType(FlipperMessageCard), findsOneWidget);

        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pump();
        expect(message(container), isNull);
        expect(find.byType(FlipperMessageCard), findsNothing);

        // Drop the hosts' timers.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 4));
      });
    }
  }
}
