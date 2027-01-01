import 'dart:async';
import 'dart:io';

import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository.dart';

import 'support/memory_rra_reg_store.dart';
import 'support/recording_tax_api.dart';

// flutter test --no-pub test/rra_register_call_sites_test.dart
//
// Products, imports, purchases and bulk add all register through the two
// `addVariant` mixins. Both must track the registration state, or an RRA
// outage leaves a half-registered item again (the PostHog bug). Hotel rooms
// must stay untracked, with their old retries and rollback.

class _FakeRepo extends Mock implements Repository {}

class _FakeTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => true;
  @override
  int get tick => 0;
}

String _source(String path) => File(path).readAsStringSync();

void main() {
  group('who tracks the registration state', () {
    for (final path in [
      'lib/sync/capella/mixins/variant_mixin.dart',
      'lib/sync/mixins/variant_mixin.dart',
    ]) {
      test('$path registers through registerProductVariantWithRra', () {
        final source = _source(path);
        expect(source, contains('registerProductVariantWithRra('));
        expect(source, isNot(contains('registerVariantWithRraForAdd(')));
      });
    }

    test('hotel rooms stay untracked', () {
      final source = _source('lib/services/hotel_room_rra_service.dart');
      expect(source, contains('registerVariantWithRraForAdd('));
      expect(source, isNot(contains('registerProductVariantWithRra(')));
      expect(source, isNot(contains('trackRegState')));
    });
  });

  group('registerProductVariantWithRra', () {
    late List<(Duration, void Function())> timers;

    setUpAll(() {
      registerFallbackValue(Variant(id: 'fb', name: 'fb', branchId: 'b1'));
    });

    setUp(() {
      resetRraRegisterState();
      LocalMode.debugSet(false);
      timers = [];
      rraResumeTimer = (duration, callback) {
        timers.add((duration, callback));
        return _FakeTimer();
      };
    });

    tearDown(() {
      resetRraRegisterState();
      LocalMode.debugSet(false);
    });

    test('tracks: a silent RRA leaves it pending, throws "not answering" at '
        'once and schedules one resume', () async {
      final order = <String>[];
      final tax = RecordingTaxApi(order);
      tax.itemReplies
        ..clear()
        ..add(noReply());
      final store = MemoryRraRegStore(order);
      final v = Variant(
        id: 'v1',
        name: 'Juice',
        branchId: 'b1',
        itemCd: 'RW2CTBJ0000001',
        itemTyCd: '2',
        stock: Stock(id: 's1', branchId: 'b1', currentStock: 5),
      );

      await expectLater(
        registerProductVariantWithRra(
          repository: _FakeRepo(),
          branchId: 'b1',
          variantToSave: v,
          variantInput: v,
          serverUrl: 'http://vsdc/',
          ebm: Ebm(
            bhfId: '00',
            tinNumber: 1,
            dvcSrlNo: '1',
            businessId: 'biz',
            branchId: 'b1',
            mrc: '',
          ),
          operation: 'create',
          tax: tax,
          store: store,
        ).timeout(const Duration(seconds: 1)),
        throwsA(isA<RraNotAnsweringException>()),
      );
      expect(tax.itemCount, 1, reason: 'no retry');
      expect(store.state('v1'), RraRegState.pending);
      expect(store.openingQty('v1'), 5);
      expect(timers.single.$1, const Duration(seconds: 60));
    });
  });
}
