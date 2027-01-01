import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/services/pos_purchase_journal_poster.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _BrokenBox extends Mock implements LocalStorage {
  @override
  String? getBusinessId() => throw StateError('store closed');
}

void main() {
  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<LocalStorage>(_BrokenBox());
  });
  tearDown(() => getIt.reset());

  // The Purchases page shows the failure instead of "declined".
  test('a draft bill that could not be dropped is an error', () async {
    final purchase = Purchase(
      spplrTin: '100000001',
      spplrNm: 'Supplier',
      spplrBhfId: '00',
      spplrInvcNo: 1,
      rcptTyCd: 'P',
      pmtTyCd: '01',
      cfmDt: '',
      salesDt: '',
      totItemCnt: 0,
      taxblAmtA: 0,
      taxblAmtB: 0,
      taxblAmtC: 0,
      taxblAmtD: 0,
      taxRtA: 0,
      taxRtB: 0,
      taxRtC: 0,
      taxRtD: 0,
      taxAmtA: 0,
      taxAmtB: 0,
      taxAmtC: 0,
      taxAmtD: 0,
      totTaxblAmt: 0,
      totTaxAmt: 0,
      totAmt: 0,
      createdAt: DateTime(2026),
    );
    await expectLater(
      PosPurchaseJournalPoster.discardPurchase(purchase: purchase),
      throwsStateError,
    );
  });
}
