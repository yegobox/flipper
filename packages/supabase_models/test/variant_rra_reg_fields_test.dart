import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/brick.g.dart';
import 'package:supabase_models/brick/models/all_models.dart';

// flutter test test/variant_rra_reg_fields_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true
//
// rraRegState / rraOpeningQty / rraSarNo record how far RRA registration got.
// They live in Ditto only and are written by targeted UPDATEs: Brick and
// toFlipperJson (the RRA payload and full-document upserts) never carry them.

const _rraFields = ['rraRegState', 'rraOpeningQty', 'rraSarNo'];

Variant _variant() => Variant(
      id: 'v1',
      branchId: 'b1',
      name: 'Juice',
      rraRegState: RraRegState.itemSaved,
      rraOpeningQty: 10,
      rraSarNo: 7,
    );

void main() {
  group('RraRegState', () {
    // Pinned by DB #36: Supabase check `variants_rra_reg_state_check` accepts
    // exactly these strings, case-sensitive. Anything else stops the
    // connector syncing the variant.
    test('holds exactly the values Supabase accepts', () {
      expect(RraRegState.pending, 'pending');
      expect(RraRegState.itemSaved, 'itemSaved');
      expect(RraRegState.done, 'done');
      expect(RraRegState.values, {'pending', 'itemSaved', 'done'});
    });
  });

  group('Variant RRA registration fields', () {
    test('are read from camelCase Ditto documents', () {
      final variant = Variant.fromJson({
        'id': 'v1',
        'branchId': 'b1',
        'name': 'Juice',
        'rraRegState': 'itemSaved',
        'rraOpeningQty': 12.5,
        // Ditto returns whole numbers as doubles.
        'rraSarNo': 7.0,
      });
      expect(variant.rraRegState, RraRegState.itemSaved);
      expect(variant.rraOpeningQty, 12.5);
      expect(variant.rraSarNo, 7);
    });

    test('are read from snake_case rows, numbers given as text', () {
      final variant = Variant.fromJson({
        'id': 'v1',
        'branchId': 'b1',
        'name': 'Juice',
        'rra_reg_state': 'pending',
        'rra_opening_qty': '5',
        'rra_sar_no': 9,
      });
      expect(variant.rraRegState, RraRegState.pending);
      expect(variant.rraOpeningQty, 5.0);
      expect(variant.rraSarNo, 9);
    });

    test('are null when the document has none', () {
      final variant = Variant.fromJson(
          {'id': 'v1', 'branchId': 'b1', 'name': 'Juice', 'rraRegState': ''});
      expect(variant.rraRegState, isNull);
      expect(variant.rraOpeningQty, isNull);
      expect(variant.rraSarNo, isNull);
    });

    test('copyWith keeps or replaces them', () {
      final kept = _variant().copyWith(name: 'Juice 1L');
      expect(kept.rraRegState, RraRegState.itemSaved);
      expect(kept.rraOpeningQty, 10);
      expect(kept.rraSarNo, 7);

      final replaced = _variant().copyWith(
        rraRegState: RraRegState.done,
        rraOpeningQty: 3,
        rraSarNo: 8,
      );
      expect(replaced.rraRegState, RraRegState.done);
      expect(replaced.rraOpeningQty, 3);
      expect(replaced.rraSarNo, 8);
    });

    test('toFlipperJson never carries them', () {
      final json = _variant().toFlipperJson();
      expect(
          json.keys.where((k) => k.toLowerCase().startsWith('rra')), isEmpty);
    });

    test('Brick never sends them to SQLite or Supabase', () {
      final adapter = VariantAdapter();
      for (final field in _rraFields) {
        expect(adapter.fieldsToSupabaseColumns.containsKey(field), isFalse,
            reason: field);
        expect(adapter.fieldsToSqliteColumns.containsKey(field), isFalse,
            reason: field);
      }
    });

    test('the Brick Ditto mirror never writes them', () async {
      final doc =
          await VariantDittoAdapter.instance.toDittoDocument(_variant());
      for (final field in _rraFields) {
        expect(doc.containsKey(field), isFalse, reason: field);
      }
    });
  });
}
