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
}
