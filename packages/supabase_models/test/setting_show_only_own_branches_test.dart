import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/models/setting.model.dart';

// flutter test test/setting_show_only_own_branches_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

void main() {
  group('Setting.showOnlyOwnBranches (Ditto-only)', () {
    test('absent in a stored doc reads as null, which the service treats as on',
        () {
      final setting = Setting.fromJson({'id': 's1'});
      expect(setting.showOnlyOwnBranches, isNull);
    });

    test('round-trips through toJson / fromJson', () {
      final off = Setting(id: 's1', showOnlyOwnBranches: false);
      final back = Setting.fromJson(off.toJson());
      expect(back.showOnlyOwnBranches, isFalse);
    });
  });
}
