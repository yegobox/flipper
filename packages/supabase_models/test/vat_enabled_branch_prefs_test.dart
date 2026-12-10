import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/repository/local_storage.dart';

// flutter test test/vat_enabled_branch_prefs_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true
void main() {
  late SharedPreferenceStorage box;

  setUp(() async {
    box = SharedPreferenceStorage();
    await box.initializePreferences();
    await box.clear();
  });

  tearDown(() async {
    await box.clear();
    box.dispose();
  });

  // The cached VAT flag is trusted only for the branch it was read for. If
  // this key were dropped, no branch would ever match and a VAT shop whose
  // EBM read fails would fall back to tax code D.
  test('vatEnabledBranchId is writable', () async {
    await box.writeString(key: 'vatEnabledBranchId', value: 'branch-1');
    expect(
      box.readString(key: 'vatEnabledBranchId'),
      'branch-1',
      reason: 'vatEnabledBranchId is missing from the LocalStorage allowlist',
    );
  });
}
