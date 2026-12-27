import 'package:flipper_dashboard/features/hotel_mode/hotel_mode_settings.dart';
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_mode_admin_section.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import '../../test_helpers/mocks.dart';

class _Sync extends Mock implements DatabaseSyncInterface {}

void main() {
  testWidgets('a room charge product that left the branch is not shown as an '
      'id', (tester) async {
    const productId = '8f4c2a1b-7d3e-4c55-9a10-2b6f0c9d1e77';
    await getIt.reset();
    addTearDown(getIt.reset);

    // No branch: nothing is loaded from or watched in Ditto.
    final box = MockBox();
    when(
      () => box.readBool(key: HotelModeSettings.enabledKey),
    ).thenReturn(true);
    when(
      () => box.readString(key: HotelModeSettings.roomChargeVariantKey),
    ).thenReturn(productId);
    final sync = _Sync();
    when(() => sync.getVariant(id: productId)).thenAnswer((_) async => null);
    final strategy = MockSyncStrategy();
    when(() => strategy.getStrategy(Strategy.capella)).thenReturn(sync);
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hotelRoomsProvider.overrideWith((ref) => Stream.value(const [])),
          hotelStaysProvider.overrideWith((ref) => Stream.value(const [])),
          hotelRraSupportedProvider.overrideWith((ref) => false),
        ],
        child: const MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          supportedLocales: FlipperLocalizationDelegates.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: HotelModeAdminSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'The room charge product is no longer on this branch. Pick another.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining(productId), findsNothing);
  });
}
