import 'dart:async';

import 'package:flipper_models/sync/capella/reference_data_ditto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/all_models.dart';

Map<String, dynamic> _row(String id, String taxType, double pct) => {
  'id': id,
  'tax_type': taxType,
  'tax_percentage': pct,
  'business_id': 'biz-1',
  'branch_id': 'branch-1',
};

Configurations _config(String id, String taxType, double pct) => Configurations(
  id: id,
  taxType: taxType,
  taxPercentage: pct,
  businessId: 'biz-1',
  branchId: 'branch-1',
);

void main() {
  group('loadTaxConfigurations', () {
    test('reads Supabase first, seeds Ditto, and sorts by tax type', () async {
      final seeded = <Configurations>[];
      var localReads = 0;

      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('c', 'C', 0), _row('b', 'B', 20)],
        readLocal: () async {
          localReads++;
          return [_config('b', 'B', 18)];
        },
        writeLocal: (config) async => seeded.add(config),
      );

      expect(configs.map((c) => c.taxType), ['B', 'C']);
      // The other device's 20 % wins over the stale Ditto 18 %.
      expect(configs.first.taxPercentage, 20);
      expect(seeded.map((c) => c.id), containsAll(['b', 'c']));
      expect(localReads, 0);
    });

    test('falls back to Ditto when Supabase fails', () async {
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => throw Exception('offline'),
        readLocal: () async => [_config('b', 'B', 18), _config('a', 'A', 0)],
        writeLocal: (_) async => fail('nothing to seed'),
      );

      expect(configs.map((c) => c.taxType), ['A', 'B']);
    });

    test('falls back to Ditto when Supabase times out', () async {
      final never = Completer<List<Map<String, dynamic>>>();
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () => never.future,
        readLocal: () async => [_config('b', 'B', 18)],
        writeLocal: (_) async {},
        remoteTimeout: const Duration(milliseconds: 20),
      );

      expect(configs.single.taxPercentage, 18);
    });

    test('rethrows the Supabase error when Ditto is empty too', () async {
      await expectLater(
        loadTaxConfigurations(
          localMode: false,
          fetchRemote: () async => throw StateError('offline'),
          readLocal: () async => const [],
          writeLocal: (_) async {},
        ),
        throwsStateError,
      );
    });

    test(
      'rethrows the Supabase error when there is no local fallback',
      () async {
        await expectLater(
          loadTaxConfigurations(
            localMode: false,
            fetchRemote: () async => throw StateError('offline'),
            writeLocal: (_) async {},
          ),
          throwsStateError,
        );
      },
    );

    test('a failed Ditto seed does not hide the Supabase rates', () async {
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('b', 'B', 18)],
        writeLocal: (_) async => throw Exception('ditto closed'),
      );

      expect(configs.single.id, 'b');
    });

    test('local mode reads Ditto and never calls Supabase', () async {
      final configs = await loadTaxConfigurations(
        localMode: true,
        fetchRemote: () async => fail('local mode must not call Supabase'),
        readLocal: () async => [_config('b', 'B', 18)],
        writeLocal: (_) async => fail('nothing to seed'),
      );

      expect(configs.single.taxType, 'B');
    });
  });

  group('saveTaxRate', () {
    test('online: sends the rate and caches the returned row', () async {
      final written = <Configurations>[];

      final saved = await saveTaxRate(
        configId: 'b',
        taxPercentage: 16,
        localMode: false,
        readLocal: () async => _config('b', 'B', 18),
        updateRemote: () async => _row('b', 'B', 16),
        writeLocal: (config) async => written.add(config),
        queueRemote: (_) async => fail('online save must not queue'),
      );

      expect(saved.taxPercentage, 16);
      expect(saved.taxType, 'B');
      expect(saved.branchId, 'branch-1');
      expect(written.single.taxPercentage, 16);
    });

    test('online: a missing row throws and queues nothing', () async {
      await expectLater(
        saveTaxRate(
          configId: 'gone',
          taxPercentage: 16,
          localMode: false,
          readLocal: () async => null,
          updateRemote: () async => null,
          writeLocal: (_) async => fail('nothing to write'),
          queueRemote: (_) async => fail('nothing to queue'),
        ),
        throwsStateError,
      );
    });

    test(
      'offline: queues the full row with tax type and branch kept',
      () async {
        final queued = <Configurations>[];
        final written = <Configurations>[];

        final saved = await saveTaxRate(
          configId: 'b',
          taxPercentage: 16,
          localMode: false,
          readLocal: () async => _config('b', 'B', 18),
          updateRemote: () async => throw Exception('offline'),
          writeLocal: (config) async => written.add(config),
          queueRemote: (config) async => queued.add(config),
        );

        for (final config in [saved, queued.single, written.single]) {
          expect(config.id, 'b');
          expect(config.taxType, 'B');
          expect(config.taxPercentage, 16);
          expect(config.branchId, 'branch-1');
          expect(config.businessId, 'biz-1');
        }
      },
    );

    test('a timed-out update takes the offline path', () async {
      final never = Completer<Map<String, dynamic>?>();
      final queued = <Configurations>[];

      await saveTaxRate(
        configId: 'b',
        taxPercentage: 16,
        localMode: false,
        readLocal: () async => _config('b', 'B', 18),
        updateRemote: () => never.future,
        writeLocal: (_) async {},
        queueRemote: (config) async => queued.add(config),
        remoteTimeout: const Duration(milliseconds: 20),
      );

      expect(queued.single.taxType, 'B');
      expect(queued.single.taxPercentage, 16);
    });

    test('offline with no Ditto copy rethrows and queues nothing', () async {
      await expectLater(
        saveTaxRate(
          configId: 'b',
          taxPercentage: 16,
          localMode: false,
          readLocal: () async => null,
          updateRemote: () async => throw StateError('offline'),
          writeLocal: (_) async => fail('nothing to write'),
          queueRemote: (_) async => fail('a partial row must not be queued'),
        ),
        throwsStateError,
      );
    });

    test(
      'local mode updates Ditto only, keeping tax type and branch',
      () async {
        final written = <Configurations>[];

        final saved = await saveTaxRate(
          configId: 'b',
          taxPercentage: 16,
          localMode: true,
          readLocal: () async => _config('b', 'B', 18),
          updateRemote: () async => fail('local mode must not call Supabase'),
          writeLocal: (config) async => written.add(config),
          queueRemote: (_) async => fail('local mode must not queue'),
        );

        expect(saved.taxType, 'B');
        expect(saved.branchId, 'branch-1');
        expect(written.single.taxPercentage, 16);
      },
    );
  });

  group('offline-saved rates and refresh', () {
    final now = DateTime.utc(2026, 12, 1, 16);

    test(
      'a refresh keeps a rate saved offline until Supabase has it',
      () async {
        final written = <Configurations>[];
        final configs = await loadTaxConfigurations(
          localMode: false,
          // Supabase still has the old 18 %: the queued write hasn't landed.
          fetchRemote: () async => [_row('b', 'B', 18), _row('a', 'A', 0)],
          readPending: () async => {
            'b': PendingTaxRate(
              _config('b', 'B', 16),
              now.subtract(const Duration(minutes: 5)),
            ),
          },
          writeLocal: (config) async => written.add(config),
          now: () => now,
        );

        expect(configs.firstWhere((c) => c.id == 'b').taxPercentage, 16);
        // The pending Ditto copy is not overwritten; A is refreshed as usual.
        expect(written.map((c) => c.id), ['a']);
      },
    );

    test('once Supabase shows the saved rate, the copy is refreshed', () async {
      final written = <Configurations>[];
      await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('b', 'B', 16)],
        readPending: () async => {
          'b': PendingTaxRate(_config('b', 'B', 16), now),
        },
        writeLocal: (config) async => written.add(config),
        now: () => now,
      );
      // Rewritten without the pending mark.
      expect(written.single.taxPercentage, 16);
    });

    test('a pending rate older than the TTL gives way to Supabase', () async {
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('b', 'B', 18)],
        readPending: () async => {
          'b': PendingTaxRate(
            _config('b', 'B', 16),
            now.subtract(pendingTaxRateTtl + const Duration(minutes: 1)),
          ),
        },
        writeLocal: (_) async {},
        now: () => now,
      );
      expect(configs.single.taxPercentage, 18);
    });

    test(
      'an offline save made during the refresh is not overwritten',
      () async {
        final written = <Configurations>[];
        var saved = false;
        final configs = await loadTaxConfigurations(
          localMode: false,
          fetchRemote: () async => [_row('a', 'A', 0), _row('b', 'B', 18)],
          // B is saved offline (16 %) while A is being written.
          readPending: () async => saved
              ? {'b': PendingTaxRate(_config('b', 'B', 16), now)}
              : const <String, PendingTaxRate>{},
          writeLocal: (config) async {
            written.add(config);
            if (config.id == 'a') saved = true;
          },
          now: () => now,
        );
        expect(written.map((c) => c.id), ['a']);
        expect(configs.firstWhere((c) => c.id == 'b').taxPercentage, 16);
      },
    );

    test('an unreadable pending list does not block the refresh', () async {
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('b', 'B', 18)],
        readPending: () async => throw StateError('ditto closed'),
        writeLocal: (_) async {},
      );
      expect(configs.single.taxPercentage, 18);
    });

    test('a row whose pending lookup fails keeps its Ditto copy', () async {
      final written = <Configurations>[];
      var lookups = 0;
      final configs = await loadTaxConfigurations(
        localMode: false,
        fetchRemote: () async => [_row('a', 'A', 0), _row('b', 'B', 18)],
        // A's lookup works; B's fails, and B may hold an unsent 16 %.
        readPending: () async {
          if (++lookups == 2) throw StateError('ditto busy');
          return const <String, PendingTaxRate>{};
        },
        writeLocal: (config) async => written.add(config),
      );
      expect(written.map((c) => c.id), ['a']);
      expect(configs.map((c) => c.taxPercentage), [0, 18]);
    });

    test('boot hydration surfaces a failed pending lookup', () async {
      await expectLater(
        loadTaxConfigurations(
          localMode: false,
          fetchRemote: () async => [_row('b', 'B', 18)],
          readPending: () async => throw StateError('ditto busy'),
          throwOnCacheWriteFailure: true,
          writeLocal: (_) async {},
        ),
        throwsStateError,
      );
    });

    test('boot hydration surfaces a cache that did not warm', () async {
      await expectLater(
        loadTaxConfigurations(
          localMode: false,
          fetchRemote: () async => [_row('b', 'B', 18)],
          throwOnCacheWriteFailure: true,
          writeLocal: (_) async => throw StateError('ditto closed'),
        ),
        throwsStateError,
      );
    });

    test('offline save writes the pending copy, after the queue', () async {
      final order = <String>[];
      await saveTaxRate(
        configId: 'b',
        taxPercentage: 16,
        localMode: false,
        readLocal: () async => _config('b', 'B', 18),
        updateRemote: () async => throw Exception('offline'),
        writeLocal: (_) async => fail('offline must write the pending copy'),
        writeLocalPending: (config) async => order.add('pending'),
        queueRemote: (config) async => order.add('queue'),
      );
      expect(order, ['queue', 'pending']);
    });

    test('a slow queue still saves the rate locally', () async {
      final never = Completer<void>();
      final pending = <Configurations>[];
      final saved = await saveTaxRate(
        configId: 'b',
        taxPercentage: 16,
        localMode: false,
        readLocal: () async => _config('b', 'B', 18),
        updateRemote: () async => throw Exception('offline'),
        writeLocal: (_) async {},
        writeLocalPending: (config) async => pending.add(config),
        queueRemote: (_) => never.future,
        queueTimeout: const Duration(milliseconds: 20),
      );
      expect(saved.taxPercentage, 16);
      expect(pending.single.taxType, 'B');
    });

    test('a queue that refuses the write changes nothing locally', () async {
      await expectLater(
        saveTaxRate(
          configId: 'b',
          taxPercentage: 16,
          localMode: false,
          readLocal: () async => _config('b', 'B', 18),
          updateRemote: () async => throw Exception('offline'),
          writeLocal: (_) async => fail('nothing to write'),
          writeLocalPending: (_) async => fail('nothing to write'),
          queueRemote: (_) async => throw StateError('queue closed'),
        ),
        throwsStateError,
      );
    });
  });

  group('TaxConfigCache', () {
    tearDown(() => TaxConfigCache.forgetBranch(null));

    test('forgetting a branch drops only its rates', () {
      TaxConfigCache.put('branch-1', 'B', _config('b', 'B', 18));
      TaxConfigCache.put('branch-2', 'B', _config('b2', 'B', 18));

      TaxConfigCache.forgetBranch('branch-1');

      expect(TaxConfigCache.get('branch-1', 'B'), isNull);
      expect(TaxConfigCache.get('branch-2', 'B'), isNotNull);
    });

    test('a read that started before a forget is not cached', () {
      final before = TaxConfigCache.generation;
      TaxConfigCache.forgetBranch('branch-1');
      expect(
        TaxConfigCache.putIfCurrent(
          'branch-1',
          'B',
          _config('b', 'B', 18),
          before,
        ),
        isFalse,
      );
      expect(TaxConfigCache.get('branch-1', 'B'), isNull);

      final now = TaxConfigCache.generation;
      expect(
        TaxConfigCache.putIfCurrent(
          'branch-1',
          'B',
          _config('b', 'B', 18),
          now,
        ),
        isTrue,
      );
      expect(TaxConfigCache.get('branch-1', 'B'), isNotNull);
    });

    test('forgetting with no branch clears everything', () {
      TaxConfigCache.put('branch-1', 'B', _config('b', 'B', 18));
      TaxConfigCache.forgetBranch(null);
      expect(TaxConfigCache.get('branch-1', 'B'), isNull);
    });
  });
}
