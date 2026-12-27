import 'package:flipper_ai_feature/src/models/data_source/data_source_models.dart';
import 'package:flipper_ai_feature/src/providers/data_source_provider.dart';
import 'package:flipper_ai_feature/src/services/data_source/data_source_services.dart';
import 'package:flipper_ai_feature/src/widgets/data_source/data_source_list_screen.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/src/widgets/data_source_messages_test.dart

/// Keeps the sources in memory: no preferences, no connection.
class _Manager extends Fake implements DataSourceManager {
  _Manager(this.sources);

  final List<DataSourceConfig> sources;

  @override
  Future<void> initialize() async {}

  @override
  List<DataSourceConfig> getDataSources() => List.of(sources);

  @override
  Map<String, DataSourceConnectionStatus> getAllConnectionStatuses() => {};

  @override
  Future<void> addDataSource(DataSourceConfig config) async =>
      sources.add(config);

  @override
  Future<void> updateDataSource(DataSourceConfig config) async {
    sources[sources.indexWhere((s) => s.id == config.id)] = config;
  }

  @override
  Future<void> removeDataSource(String id) async =>
      sources.removeWhere((s) => s.id == id);
}

void main() {
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  Future<_Manager> pumpList(WidgetTester tester,
      {bool withSource = true}) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final manager = _Manager([
      if (withSource)
        DataSourceConfig.supabase(
          id: 'ds-1',
          name: 'Shop data',
          supabaseUrl: 'https://shop.example',
          anonKey: 'test-key',
        ),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [dataSourceManagerProvider.overrideWithValue(manager)],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: const DataSourceListScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    return manager;
  }

  /// [text] on a success card, with the dialog gone.
  void expectSuccess(String text) {
    expect(find.byType(AlertDialog), findsNothing);
    final snackBar = find.byType(SnackBar);
    expect(find.descendant(of: snackBar, matching: find.text(text)),
        findsOneWidget);
    expect(
        find.descendant(
            of: snackBar, matching: find.byIcon(Icons.check_circle_rounded)),
        findsOneWidget);
  }

  testWidgets('connecting a source says so', (tester) async {
    final manager = await pumpList(tester, withSource: false);
    await tester.tap(find.text(l10n.aiDataSourceConnectFirst));
    await tester.pumpAndSettle();
    for (final (label, value) in [
      (l10n.aiDataSourceConnectionName, 'New shop'),
      (l10n.aiDataSourceSupabaseUrl, 'https://new.example'),
      (l10n.aiDataSourceAnonKey, 'test-key'),
    ]) {
      await tester.enterText(find.widgetWithText(TextField, label), value);
    }
    await tester.tap(find.text(l10n.aiDataSourceConnect));
    await tester.pumpAndSettle();
    expect(manager.sources.single.name, 'New shop');
    expectSuccess(l10n.aiDataSourceConnected);
  });

  testWidgets('editing a source says it was updated', (tester) async {
    final manager = await pumpList(tester);
    await tester.tap(find.byIcon(Icons.edit));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, l10n.aiDataSourceConnectionName),
        'Renamed');
    await tester.tap(find.text(l10n.aiDataSourceUpdate));
    await tester.pumpAndSettle();
    expect(manager.sources.single.name, 'Renamed');
    expectSuccess(l10n.aiDataSourceUpdated);
  });

  testWidgets('deleting a source names it', (tester) async {
    final manager = await pumpList(tester);
    await tester.tap(find.byIcon(Icons.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    expect(manager.sources, isEmpty);
    expectSuccess(l10n.aiDataSourceDeleted('Shop data'));
  });
}
