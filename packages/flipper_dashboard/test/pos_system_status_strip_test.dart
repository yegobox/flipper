// The desktop shell shows system status (tax server / connectivity) as a
// compact strip under the top bar instead of the full-width red AppBar.
//
// Run from `flipper/packages/flipper_dashboard`:
//   flutter test test/pos_system_status_strip_test.dart --dart-define=FLUTTER_TEST_ENV=true

import 'package:flipper_dashboard/devices.dart' show deviceListProvider;
import 'package:flipper_dashboard/features/delegations/delegation_offline_note.dart';
import 'package:flipper_dashboard/flipper_app.dart' show StatusAppBar;
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/pos_system_status_strip.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart'
    show statusColorProvider, statusTextProvider;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:stacked/stacked.dart' show ListenableServiceMixin;
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

/// The real service's own mixin: it fails when a listener leaves while it is
/// telling them.
class _Settings extends Fake
    with ListenableServiceMixin
    implements SettingsService {
  @override
  bool enableSaleExchange = false;
  void turnOn() {
    enableSaleExchange = true;
    notifyListeners();
  }
}

Widget _host(
  String? status, {
  String? signer,
  bool exchanges = false,
  Widget? child,
}) {
  return ProviderScope(
    // Each screen starts from its own overrides.
    key: UniqueKey(),
    overrides: [
      statusTextProvider.overrideWith((ref) => Stream.value(status)),
      statusColorProvider.overrideWith((ref) => Stream.value(Colors.red)),
      exchangesSignHereProvider.overrideWithBuild((_, _) => exchanges),
      signsElsewhereProvider.overrideWithValue(
        signer == null ? null : (id: 'counter', name: signer),
      ),
    ],
    child: MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: FlipperAppLocalizations.localizationsDelegates,
      supportedLocales: FlipperAppLocalizations.supportedLocales,
      home: Scaffold(
        body: Column(children: [child ?? const PosSystemStatusStrip()]),
      ),
    ),
  );
}

void main() {
  testWidgets('renders nothing while there is no status', (tester) async {
    await tester.pumpWidget(_host(''));
    await tester.pump();
    expect(find.byType(Container), findsNothing);
    expect(find.byKey(const Key('pos-status-tax-settings')), findsNothing);
  });

  testWidgets('tax server down → friendly copy + Tax settings action', (
    tester,
  ) async {
    await tester.pumpWidget(_host(PosSystemStatusStrip.taxServerDownMessage));
    await tester.pump();

    expect(find.textContaining('RRA tax server unreachable'), findsOneWidget);
    expect(find.byKey(const Key('pos-status-tax-settings')), findsOneWidget);
    // Compact: a single 32px strip, not an AppBar.
    final box = tester.getSize(find.byType(PosSystemStatusStrip));
    expect(box.height, PosSystemStatusStrip.height);
    expect(find.byType(AppBar), findsNothing);
  });

  testWidgets('internet down → offline copy, no Tax settings action', (
    tester,
  ) async {
    await tester.pumpWidget(_host(PosSystemStatusStrip.internetDownMessage));
    await tester.pump();

    expect(find.textContaining('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('pos-status-tax-settings')), findsNothing);
  });

  testWidgets('unknown status text is shown verbatim', (tester) async {
    await tester.pumpWidget(_host('Printer offline'));
    await tester.pump();
    expect(find.text('Printer offline'), findsOneWidget);
  });

  testWidgets('another computer signs: says so instead of an alarm', (
    tester,
  ) async {
    const down = PosSystemStatusStrip.taxServerDownMessage;
    const says = 'signed and printed on Front counter';
    await tester.pumpWidget(_host(down, signer: 'Front counter'));
    await tester.pump();
    final text = tester.widget<Text>(find.textContaining(says));
    expect(text.style?.color, PosTokens.blue);
    expect(find.textContaining('RRA tax server'), findsNothing);
    expect(find.byKey(const Key('pos-status-tax-settings')), findsNothing);

    // Exchanges are signed here whatever the setting.
    await tester.pumpWidget(
      _host(down, signer: 'Front counter', exchanges: true),
    );
    await tester.pump();
    expect(find.textContaining('Exchanges wait'), findsOneWidget);

    // The phone's bar too.
    await tester.pumpWidget(
      _host(
        down,
        signer: '',
        child: const SizedBox(height: 56, child: StatusAppBar()),
      ),
    );
    await tester.pump();
    expect(find.textContaining('on the other computer'), findsOneWidget);
    expect(
      tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
      PosTokens.blue,
    );
  });

  testWidgets('no internet is still said when another computer signs', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(PosSystemStatusStrip.internetDownMessage, signer: 'Front counter'),
    );
    await tester.pump();
    expect(find.textContaining('No internet connection'), findsOneWidget);
  });

  test('only "Sign and print" hands the signing to the other computer', () {
    final box = MockBox();
    getIt.registerSingleton<LocalStorage>(box);
    addTearDown(getIt.reset);
    var signsThere = true;
    when(
      () => box.readBool(key: 'enableTransactionDelegation'),
    ).thenAnswer((_) => signsThere);
    when(
      () => box.readString(key: any(named: 'key')),
    ).thenReturn('Front counter');
    when(() => box.selectedDelegationDeviceId()).thenReturn('counter');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(signsElsewhereProvider)?.name, 'Front counter');
    signsThere = false;
    container.invalidate(signsElsewhereProvider);
    expect(container.read(signsElsewhereProvider), isNull);
  });

  test('linked devices leave out the removed ones', () async {
    final box = MockBox();
    final db = MockDatabaseSync();
    final strategy = MockSyncStrategy();
    when(() => box.getBusinessId()).thenReturn('biz');
    when(() => strategy.current).thenReturn(db);
    when(() => db.getDevices(businessId: 'biz')).thenAnswer(
      (_) async => [
        Device(id: 'here'),
        Device(id: 'gone', deletedAt: DateTime(2026)),
      ],
    );
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    addTearDown(getIt.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final devices = await container.read(deviceListProvider.future);
    expect(devices.single.id, 'here');
  });

  test('follows the exchange setting', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(exchangesSignHereProvider), isFalse);

    addTearDown(getIt.reset);
    final settings = _Settings();
    getIt.registerSingleton<SettingsService>(settings);
    container.invalidate(exchangesSignHereProvider);
    container.listen(exchangesSignHereProvider, (_, _) {});
    expect(container.read(exchangesSignHereProvider), isFalse);
    settings.addListener(() {});
    settings.turnOn();
    expect(container.read(exchangesSignHereProvider), isTrue);
  });
}
