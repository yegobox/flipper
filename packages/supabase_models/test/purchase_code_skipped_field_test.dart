import 'package:brick_sqlite/brick_sqlite.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/brick.g.dart';
import 'package:supabase_models/brick/models/all_models.dart';

// flutter test test/purchase_code_skipped_field_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true
//
// `ITransaction.purchaseCodeSkipped` records how RRA signed a TIN sale, so its
// refund or copy is signed the same way. It lives in SQLite and Ditto only;
// Supabase gets it from the data-connector mirror.

class _Sqlite extends Fake implements SqliteProvider<SqliteModel> {
  @override
  Future<List<Map<String, dynamic>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async =>
      const [];
}

ITransaction _sale({bool? purchaseCodeSkipped}) => ITransaction(
      id: 't1',
      branchId: 'b1',
      status: 'completed',
      transactionType: 'Sale',
      paymentType: 'CASH',
      subTotal: 100,
      cashReceived: 100,
      customerChangeDue: 0,
      updatedAt: DateTime.utc(2026, 12, 2),
      isIncome: true,
      isExpense: false,
      agentId: 'a1',
      customerTin: '999941411',
      purchaseCodeSkipped: purchaseCodeSkipped,
    );

void main() {
  final provider = _Sqlite();

  test('copyWith keeps or replaces it', () {
    expect(_sale(purchaseCodeSkipped: true).copyWith().purchaseCodeSkipped,
        isTrue);
    expect(
      _sale(purchaseCodeSkipped: true)
          .copyWith(purchaseCodeSkipped: false)
          .purchaseCodeSkipped,
      isFalse,
    );
    expect(_sale().purchaseCodeSkipped, isNull);
  });

  for (final value in [true, false, null]) {
    test('round-trips $value through SQLite', () async {
      final adapter = ITransactionAdapter();
      final row = await adapter.toSqlite(
        _sale(purchaseCodeSkipped: value),
        provider: provider,
      );
      expect(
          row['purchase_code_skipped'], value == null ? null : (value ? 1 : 0));
      final back = await adapter.fromSqlite(
        {...row, '_brick_id': 1},
        provider: provider,
      );
      expect(back.purchaseCodeSkipped, value);
      expect(
        adapter.fieldsToSqliteColumns['purchaseCodeSkipped']?.columnName,
        'purchase_code_skipped',
      );
    });
  }

  test('never sent to Supabase by Brick', () {
    expect(
      ITransactionAdapter()
          .fieldsToSupabaseColumns
          .containsKey('purchaseCodeSkipped'),
      isFalse,
    );
  });
}
