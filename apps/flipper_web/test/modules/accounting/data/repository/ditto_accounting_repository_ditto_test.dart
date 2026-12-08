// Books' transaction reads against a real local Ditto store in
// DQL_STRICT_MODE, as production runs. `flutter test` has no Ditto native
// library, so these skip unless LIBDITTOFFI_PATH points at one, e.g.
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/modules/accounting/data/repository/ditto_accounting_repository_ditto_test.dart
import 'dart:async';
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/sync/utils/local_store_indexes.dart';
import 'package:flipper_web/modules/accounting/data/repository/ditto_accounting_repository.dart';
import 'package:flipper_web/services/ditto_mixins/accounting_mixin.dart';
import 'package:flipper_web/services/ditto_mixins/ditto_core_mixin.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

class _AccountingStore extends DittoCore with AccountingMixin {}

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  final skip = hasDitto
      ? null
      : 'set LIBDITTOFFI_PATH to run against a real Ditto store';
  const branch = 'b1';

  late Directory dir;
  late Ditto ditto;
  late DittoAccountingRepository repo;

  Future<void> insert(Map<String, dynamic> doc) => ditto.store.execute(
    'INSERT INTO transactions DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
    arguments: {'doc': doc},
  );

  /// A completed sale, [i] seconds into the year: newer sales have higher i.
  Map<String, dynamic> sale(int i, {Map<String, dynamic> extra = const {}}) => {
    '_id': 's${i.toString().padLeft(5, '0')}',
    'branchId': branch,
    'status': 'completed',
    'subTotal': 100,
    'isLoan': false,
    'isExpense': false,
    'remainingBalance': 0,
    'createdAt': DateTime.utc(
      2026,
      1,
      1,
    ).add(Duration(seconds: i)).toIso8601String(),
    ...extra,
  };

  setUp(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('ditto_books_txns');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeee8',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    await ditto.store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');
    for (final statement in localStoreIndexStatements()) {
      await ditto.store.execute(statement);
    }
    final service = _AccountingStore()..setDitto(ditto);
    repo = DittoAccountingRepository(service, store: () => ditto.store);
  });

  tearDown(() async {
    if (!hasDitto) return;
    await ditto.close();
    await dir.delete(recursive: true);
  });

  test(
    'the whole history pages through every sale once, newest first',
    () async {
      const n = 2 * DittoAccountingRepository.allHistoryPageSize + 17;
      for (var i = 0; i < n; i++) {
        await insert(sale(i));
      }
      // Not finalized, or worth nothing: never in Books.
      await insert({...sale(n), '_id': 'cart', 'status': 'pending'});
      await insert({...sale(n + 1), '_id': 'zero', 'subTotal': 0});

      final seen = <String>[];
      var pages = 0;
      while (true) {
        final page = await repo.fetchTransactions(
          branchId: branch,
          offset: seen.length,
        );
        pages++;
        expect(
          page.length,
          lessThanOrEqualTo(DittoAccountingRepository.allHistoryPageSize),
        );
        seen.addAll([for (final r in page) r['_id'] as String]);
        if (page.length < DittoAccountingRepository.allHistoryPageSize) break;
      }
      expect(pages, 3);
      expect(seen, [
        for (var i = n - 1; i >= 0; i--) 's${i.toString().padLeft(5, '0')}',
      ]);
    },
    skip: skip,
  );

  test('sales stamped with the same time across a page boundary each come '
      'back once', () async {
    final stamp = DateTime.utc(
      2026,
    ).add(const Duration(seconds: 500)).toIso8601String();
    // 3 newer, 9 sharing one time, 3 older: pages of 4 cut the ties twice.
    for (var i = 0; i < 3; i++) {
      await insert(sale(1000 + i));
    }
    for (var i = 0; i < 9; i++) {
      await insert({...sale(0), '_id': 'tie$i', 'createdAt': stamp});
    }
    for (var i = 0; i < 3; i++) {
      await insert(sale(i));
    }
    final seen = <String>[];
    while (true) {
      final page = await repo.fetchTransactions(
        branchId: branch,
        limit: 4,
        offset: seen.length,
      );
      seen.addAll([for (final r in page) r['_id'] as String]);
      if (page.length < 4) break;
    }
    expect(seen, [
      's01002',
      's01001',
      's01000',
      for (var i = 8; i >= 0; i--) 'tie$i',
      's00002',
      's00001',
      's00000',
    ]);
  }, skip: skip);

  test('a period read takes an offset without a limit', () async {
    for (var i = 0; i < 5; i++) {
      await insert(sale(i));
    }
    final rest = await repo.fetchTransactions(
      branchId: branch,
      startDate: DateTime(2025, 12, 1),
      offset: 2,
    );
    expect([for (final r in rest) r['_id']], ['s00002', 's00001', 's00000']);
  }, skip: skip);

  test(
    'open balances come straight from DQL, camelCase or snake_case',
    () async {
      for (var i = 0; i < 300; i++) {
        await insert(sale(i));
      }
      await insert(
        sale(1000, extra: {'isLoan': true, 'remainingBalance': 400}),
      );
      // A loan paid off, and a bill paid in full: nothing owed.
      await insert(sale(1001, extra: {'isLoan': true, 'remainingBalance': 0}));
      await insert(
        sale(1002, extra: {'isExpense': true, 'remainingBalance': 0}),
      );
      await insert(
        sale(1003, extra: {'isExpense': true, 'remainingBalance': 250}),
      );
      // A parked credit sale is still owed.
      await insert(
        sale(
          1004,
          extra: {'status': 'parked', 'isLoan': true, 'remainingBalance': 90},
        ),
      );
      // A legacy snake_case loan.
      await insert({
        '_id': 'legacy',
        'branch_id': branch,
        'status': 'completed',
        'sub_total': 500,
        'is_loan': true,
        'remaining_balance': 120,
        'created_at': '2026-03-01T00:00:00.000Z',
      });
      // Another branch's loan stays out.
      await insert({
        ...sale(1005, extra: {'isLoan': true, 'remainingBalance': 70}),
        '_id': 'other',
        'branchId': 'b2',
      });

      final (:query, :args) = DittoAccountingRepository.salesQuery(
        branchId: branch,
        openBalancesOnly: true,
      );
      final raw = await ditto.store.execute(query, arguments: args);
      final ids = {for (final i in raw.items) i.value['_id'] as String};
      expect(ids, {'s01000', 's01003', 's01004', 'legacy'});

      final rows = await repo
          .watchTransactions(branchId: branch, openBalancesOnly: true)
          .first;
      expect({for (final r in rows) r['_id']}, ids);
    },
    skip: skip,
  );

  test('a big read leaves the UI isolate free between slices', () async {
    const n = 4000;
    // In batches: one insert per sale outran the test timeout on a busy
    // machine.
    for (var b = 0; b < n; b += 500) {
      final docs = {
        for (var i = b; i < b + 500; i++)
          'd$i': sale(i, extra: {'note': 'x' * 200}),
      };
      await ditto.store.execute(
        'INSERT INTO transactions DOCUMENTS '
        '${docs.keys.map((k) => '(:$k)').join(', ')}',
        arguments: docs,
      );
    }
    // A timer that should fire every millisecond: the longest gap between
    // two ticks is the longest the read held the isolate.
    var last = DateTime.now();
    var longest = Duration.zero;
    final tick = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final now = DateTime.now();
      final gap = now.difference(last);
      if (gap > longest) longest = gap;
      last = now;
    });
    final rows = await repo.fetchTransactions(
      branchId: branch,
      startDate: DateTime(2026, 1, 1),
    );
    tick.cancel();
    expect(rows, hasLength(n));
    debugPrint('longest UI gap while reading $n sales: $longest');
    expect(longest, lessThan(const Duration(milliseconds: 250)));
  }, skip: skip);
}
