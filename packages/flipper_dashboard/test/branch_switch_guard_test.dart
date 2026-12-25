// The branch switch guard used to be a `branch_switching` flag in the box.
// Killing a frozen till from Task Manager between setting and clearing it
// left it set, and every later switch was ignored until the user logged out.
// The guard now lives in memory (BranchSwitchTrace), so a kill clears it.
//
// Run from `flipper/packages/flipper_dashboard`:
//   flutter test test/branch_switch_guard_test.dart

import 'dart:async';

import 'package:flipper_dashboard/BranchSelectionMixin.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/utils/branch_switch_trace.dart';
import 'package:flipper_models/db_model_export.dart' show Branch;
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

class _MockAppService extends Mock implements AppService {}

class _Host extends ConsumerStatefulWidget {
  const _Host();

  @override
  ConsumerState<_Host> createState() => _HostState();
}

class _HostState extends ConsumerState<_Host> with BranchSelectionMixin<_Host> {
  List<Branch>? listed;

  @override
  Widget build(BuildContext context) {
    final branches = listed;
    if (branches == null) return const SizedBox();
    return buildBranchList(
      branches: branches,
      onBranchSelected: (_, _) {},
      loadingItemId: null,
    );
  }
}

void main() {
  late MockBox box;
  final branch = Branch(id: 'branch-1', name: 'One', businessId: 'biz-1');

  setUp(() async {
    await getIt.reset();
    box = MockBox();
    getIt
      ..registerSingleton<LocalStorage>(box)
      ..registerSingleton<AppService>(_MockAppService());
    when(() => box.getBranchId()).thenReturn(branch.id);
  });

  tearDown(() async {
    BranchSwitchTrace.resetForTest();
    await getIt.reset();
  });

  Future<_HostState> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: FlipperLocalizationDelegates.delegates,
          home: const Scaffold(body: _Host()),
        ),
      ),
    );
    return tester.state<_HostState>(find.byType(_Host));
  }

  Future<List<String>> select(WidgetTester tester, _HostState host) async {
    final calls = <String>[];
    await host.handleBranchSelection(
      branch,
      host.context,
      setLoadingState: (id) => calls.add('loading:$id'),
      setDefaultBranch: (_) async => calls.add('setDefault'),
      onComplete: () => calls.add('complete'),
      setIsLoading: (v) => calls.add('isLoading:$v'),
    );
    await tester.pump();
    return calls;
  }

  testWidgets('a switch releases the guard when it ends', (tester) async {
    final host = await pumpHost(tester);

    // Already on that branch: nothing changes, but the switch runs through.
    expect(await select(tester, host), [
      'loading:branch-1',
      'isLoading:true',
      'complete',
      'loading:null',
      'isLoading:false',
    ]);
    expect(BranchSwitchTrace.isRunning, isFalse);
    verifyNever(
      () => box.writeBool(
        key: 'branch_switching',
        value: any(named: 'value'),
      ),
    );

    // So the next one is not refused.
    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('a loading callback that throws still releases the guard', (
    tester,
  ) async {
    final host = await pumpHost(tester);

    // A disposed widget's setState throws as the switch starts.
    final calls = <String>[];
    await host.handleBranchSelection(
      branch,
      host.context,
      setLoadingState: (id) {
        if (id != null) throw StateError('setState() called after dispose()');
        calls.add('loading:$id');
      },
      setDefaultBranch: (_) async {},
      onComplete: () => calls.add('complete'),
      setIsLoading: (v) => calls.add('isLoading:$v'),
    );
    await tester.pump();

    expect(calls, ['loading:null', 'isLoading:false']);
    expect(BranchSwitchTrace.isRunning, isFalse);
    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('a missing AppService still releases the guard', (tester) async {
    final host = await pumpHost(tester);
    await getIt.unregister<AppService>();

    expect(await select(tester, host), isNot(contains('complete')));
    expect(BranchSwitchTrace.isRunning, isFalse);

    getIt.registerSingleton<AppService>(_MockAppService());
    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('a cleanup callback that throws still releases the guard', (
    tester,
  ) async {
    final host = await pumpHost(tester);

    await expectLater(
      host.handleBranchSelection(
        branch,
        host.context,
        setLoadingState: (_) => throw StateError('disposed'),
        setDefaultBranch: (_) async {},
        onComplete: () {},
        setIsLoading: (_) {},
      ),
      throwsStateError,
    );
    await tester.pump();

    expect(BranchSwitchTrace.isRunning, isFalse);
    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('a second switch while one runs is ignored', (tester) async {
    final host = await pumpHost(tester);
    final running = BranchSwitchTrace.begin(untilPainted: () async {})!;

    expect(await select(tester, host), isEmpty);

    await running.end();
    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('a flag a killed run left in the box no longer blocks', (
    tester,
  ) async {
    when(() => box.readBool(key: 'branch_switching')).thenReturn(true);
    final host = await pumpHost(tester);

    expect(await select(tester, host), contains('complete'));
  });

  testWidgets('the branch list and the switch dialog show other branches', (
    tester,
  ) async {
    when(() => box.getBusinessId()).thenReturn('biz-1');
    when(() => box.readBool(key: any(named: 'key'))).thenReturn(null);
    final other = Branch(
      id: 'branch-2',
      name: 'Two',
      businessId: 'biz-1',
      isDefault: false,
    );
    final host = await pumpHost(tester);

    host.setState(() => host.listed = [other]);
    await tester.pump();
    expect(find.text('Two'), findsOneWidget);
    host.setState(() => host.listed = null);
    await tester.pump();

    unawaited(
      host.showBranchSwitchDialog(
        context: host.context,
        branches: [branch, other],
        setDefaultBranch: (_) async {},
        handleBranchSelection:
            (
              b,
              c, {
              required setLoadingState,
              required setDefaultBranch,
              required onComplete,
              required setIsLoading,
            }) async {},
        onLogout: () async {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Two'), findsWidgets);
  });
}
