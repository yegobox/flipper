// runAccountingPostSyncBootstrap against a fake Ditto: the first-frame wait,
// a rebuild or a scope switch during it, and the bootstrap's capped retry.
import 'dart:async';

import 'package:flipper_web/core/ditto/accounting_cloud_sync.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:flipper_web/modules/accounting/data/accounting_backend_config.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/services/accounting_bootstrap_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/accounting_unit_test_overrides.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

// Ditto, Sync and Store are final classes; the bootstrap takes the handle as
// `dynamic` (accountingBootstrapDitto), so these stand in for them.

class _Item {
  _Item(this.value);
  final Map<String, dynamic> value;
}

class _Result {
  _Result(this.items);
  final List<_Item> items;
}

class _Store {
  Future<_Result> execute(
    String dql, {
    Map<String, dynamic> arguments = const {},
  }) async {
    // The chart of accounts has replicated.
    if (dql.contains('FROM chart_of_accounts')) {
      return _Result([
        _Item({'_id': 'coa-1'}),
      ]);
    }
    return _Result([]);
  }
}

class _Subscription {
  void cancel() {}
}

class _Sync {
  /// Every registration, with its query and arguments, in order.
  final registered = <String>[];

  _Subscription registerSubscription(
    String dql, {
    Map<String, dynamic> arguments = const {},
  }) {
    registered.add('$dql $arguments');
    return _Subscription();
  }
}

class _Ditto {
  final sync = _Sync();
  final store = _Store();
}

class _Bootstrap extends Fake implements AccountingBootstrapService {
  @override
  Future<BootstrapAccountingResult> ensureBusinessReady(
    String businessId,
  ) async => const BootstrapAccountingResult(seeded: false, alreadyReady: true);
}

/// The bootstrap a Books provider runs, rebuilt by invalidating it.
final _boot = FutureProvider<void>(runAccountingPostSyncBootstrap);

/// The business the container is on; change it and invalidate
/// [accountingBusinessIdProvider] to switch.
var _business = '';

const _branch = 'branch-1';
var _n = 0;

void main() {
  // Before any test replaces it.
  final defaultDitto = accountingBootstrapDitto;
  late _Ditto ditto;
  late ProviderContainer container;

  setUp(() {
    // Subscription keys and the bootstrap scope are remembered per process.
    _business = 'boot-biz-${_n++}';
    ditto = _Ditto();
    resetAccountingCloudSubscriptionKeys();
    accountingBootstrapDitto = (_) => ditto;
    accountingFirstFrameYield = const Duration(milliseconds: 300);
    accountingSubscriptionPace = Duration.zero;
    accountingEvictionDelay = Duration.zero;
    container = ProviderContainer(
      overrides: [
        accountingBackendStrategyProvider.overrideWithValue(
          AccountingBackendStrategy.ditto,
        ),
        accountingBusinessIdProvider.overrideWith((ref) => _business),
        accountingBranchIdProvider.overrideWithValue(_branch),
        accountingBootstrapServiceProvider.overrideWithValue(_Bootstrap()),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    accountingBootstrapDitto = defaultDitto;
  });

  /// Starts the bootstrap, kept alive across rebuilds.
  Future<void> boot() {
    container.listen(_boot, (_, _) {});
    return container.read(_boot.future);
  }

  int specCount(String business) => accountingCloudSubscriptionSpecs(
    businessId: business,
    branchId: _branch,
  ).length;

  test('subscribes after the first-frame wait', () async {
    final done = boot();
    // Nothing synchronous touches Ditto before the first frame.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(ditto.sync.registered, isEmpty);

    await done;
    expect(ditto.sync.registered, hasLength(specCount(_business)));
  });

  test(
    'a rebuild during the first-frame wait still subscribes, once',
    () async {
      unawaited(boot());
      await Future<void>.delayed(const Duration(milliseconds: 5));

      // What DittoBootstrap does once Ditto starts on a first open.
      container.invalidate(_boot);
      await container.read(_boot.future);

      final registered = ditto.sync.registered;
      expect(registered, hasLength(specCount(_business)));
      expect(registered.toSet(), hasLength(registered.length));
    },
  );

  test(
    'a scope switch during the wait subscribes only the new scope',
    () async {
      final old = _business;
      unawaited(boot());
      await Future<void>.delayed(const Duration(milliseconds: 5));

      _business = 'boot-biz-${_n++}';
      container.invalidate(accountingBusinessIdProvider);
      container.invalidate(_boot);
      await container.read(_boot.future);
      // Let the old run wake from its wait too.
      await Future<void>.delayed(const Duration(milliseconds: 400));

      final registered = ditto.sync.registered;
      expect(registered.where((r) => r.contains(old)), isEmpty);
      // Every key of the new scope, once; its business keys name it.
      expect(registered, hasLength(specCount(_business)));
      expect(registered.where((r) => r.contains(_business)), isNotEmpty);
    },
  );

  test('without Ditto open it returns at once', () async {
    accountingBootstrapDitto = (_) => null;
    await boot();
    expect(ditto.sync.registered, isEmpty);
  });

  test('the default handle is the Ditto service\'s instance', () {
    final p = Provider<bool>(
      (ref) => identical(
        defaultDitto(ref),
        ref.read(dittoServiceProvider).dittoInstance,
      ),
    );
    expect(container.read(p), isTrue);
  });

  test('the stream refresh after a missed COA is delayed', () async {
    final logs = <String>[];
    final print = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => logs.add(m ?? '');
    addTearDown(() => debugPrint = print);

    final p = Provider<void>(scheduleAccountingReplicationRefreshForTest);
    container.listen(p, (_, _) {});
    container.read(p);
    expect(logs.where((m) => m.contains('delayed stream refresh')), isEmpty);
  });

  group('bootstrap retry', () {
    test('is capped at three, backing off', () {
      final error = StateError('ditto busy');
      expect(accountingBootstrapRetry(0, error), const Duration(seconds: 2));
      expect(accountingBootstrapRetry(1, error), const Duration(seconds: 4));
      expect(accountingBootstrapRetry(2, error), const Duration(seconds: 8));
      expect(accountingBootstrapRetry(3, error), isNull);
    });

    test('a transient failure recovers on the next attempt', () async {
      var attempts = 0;
      final ledger = _FlakyLedger(
        onSeed: () {
          if (attempts++ == 0) throw StateError('transient');
        },
      );
      final books = ProviderContainer(
        overrides: [
          ...accountingUnitTestOverrides(),
          selectedBusinessRestoreProvider.overrideWith((ref) async {}),
          accountingBusinessIdProvider.overrideWithValue('retry-biz'),
          accountingBranchIdProvider.overrideWithValue(_branch),
          accountingLedgerRepositoryProvider.overrideWithValue(ledger),
        ],
      );
      addTearDown(books.dispose);
      books.listen(accountingCoaBootstrapProvider, (_, _) {});

      // The first attempt fails; Riverpod retries after
      // accountingBootstrapRetry(0, _), 2 s, and that attempt succeeds.
      await books
          .read(accountingCoaBootstrapProvider.future)
          .timeout(const Duration(seconds: 5));

      expect(attempts, 2);
      expect(books.read(accountingCoaBootstrapProvider).hasError, isFalse);
    });
  });
}

class _FlakyLedger extends FakeAccountingLedgerRepository {
  _FlakyLedger({required this.onSeed});
  final void Function() onSeed;

  @override
  Future<void> ensureSeeded({required String businessId}) async => onSeed();
}
