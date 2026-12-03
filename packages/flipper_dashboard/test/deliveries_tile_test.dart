import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_dashboard/widgets/dashboard_all_apps_catalog.dart';
import 'package:flipper_dashboard/widgets/dashboard_app_access.dart';
import 'package:flipper_models/db_model_export.dart' show Access, Tenant;
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/repository/storage.dart';

const _me = 'u-1';

class _Box extends Fake implements LocalStorage {
  _Box(this.userId);

  final String? userId;

  @override
  String? getUserId() => userId;

  @override
  String? getBusinessId() => 'biz-1';

  @override
  String? readString({required String key}) => null;

  @override
  bool? readBool({required String key}) => null;
}

const _deliveries = DashboardAllAppTile(
  page: 'Deliveries',
  label: 'Deliveries',
  icon: Icons.local_shipping_outlined,
  color: Colors.black,
  feature: AppFeature.Driver,
);

Access _grant({String status = 'active', String level = 'read'}) => Access(
  userId: _me,
  featureName: AppFeature.Driver,
  status: status,
  accessLevel: level,
);

void main() {
  tearDown(() async => getIt.reset());

  /// The tile and [dashboardCanOpenDeliveries] for a signed-in [tenant] with
  /// [accesses], as the sender's driver list would judge them.
  Future<({bool tile, bool gate, bool roster})> judge(
    WidgetTester tester, {
    Tenant? tenant,
    List<Access> accesses = const [],
    String? userId = _me,
  }) async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_Box(userId));
    late bool tile;
    late bool gate;
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          tenantProvider(_me).overrideWith((ref) async => tenant),
          allAccessesProvider(_me).overrideWith((ref) async => accesses),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              tile = dashboardAppTileVisible(ref, _deliveries);
              gate = dashboardCanOpenDeliveries(ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final roster = isTransferDriver(tenant, accesses, DateTime.now());
    return (tile: tile, gate: gate, roster: roster);
  }

  testWidgets('a Driver-type tenant with no grant gets the tile', (
    tester,
  ) async {
    final r = await judge(
      tester,
      tenant: Tenant(userId: _me, name: 'Jean', type: 'Driver'),
    );
    expect(r, (tile: true, gate: true, roster: true));
  });

  testWidgets('any live Driver grant gets the tile, as on the roster', (
    tester,
  ) async {
    final r = await judge(
      tester,
      tenant: Tenant(userId: _me, name: 'Aline', type: 'Agent'),
      accesses: [_grant()],
    );
    expect(r, (tile: true, gate: true, roster: true));
  });

  testWidgets('no Driver type and no live grant: no tile, not a driver', (
    tester,
  ) async {
    final r = await judge(
      tester,
      tenant: Tenant(userId: _me, name: 'Aline', type: 'Agent'),
      accesses: [_grant(status: 'inactive')],
    );
    expect(r, (tile: false, gate: false, roster: false));
  });

  testWidgets('nobody signed in: no tile', (tester) async {
    final r = await judge(tester, userId: null);
    expect(r.tile, isFalse);
    expect(r.gate, isFalse);
  });
}
