import 'package:flipper_dashboard/ordering/ordering_state.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

// flutter test test/ordering_own_branches_scope_test.dart --no-test-assets --dart-define=FLUTTER_TEST_ENV=true

class _FakeSettings with ChangeNotifier implements SettingsService {
  _FakeSettings(this._own);
  bool _own;

  @override
  bool get showOnlyOwnBranches => _own;

  void flip(bool value) {
    _own = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('orderingBusinessScope', () {
    test('default (own branches only) scopes to this business', () {
      expect(
        orderingBusinessScope(ownBranchesOnly: true, businessId: 'biz1'),
        'biz1',
      );
    });

    test('toggle off lists every business', () {
      expect(
        orderingBusinessScope(ownBranchesOnly: false, businessId: 'biz1'),
        isNull,
      );
    });
  });

  group('supplierInScope', () {
    final own = Branch(id: 'b1', businessId: 'biz1');
    final other = Branch(id: 'b2', businessId: 'biz2');

    test('own-only keeps this business and drops others', () {
      expect(supplierInScope(own, 'biz1'), isTrue);
      expect(supplierInScope(other, 'biz1'), isFalse);
    });

    test('no scope keeps every branch', () {
      expect(supplierInScope(other, null), isTrue);
    });
  });

  group('orderingOwnBranchesOnlyProvider', () {
    test('follows the setting and rebuilds when it flips', () {
      final settings = _FakeSettings(true);
      final container = ProviderContainer(
        overrides: [orderingSettingsProvider.overrideWithValue(settings)],
      );
      addTearDown(container.dispose);
      final seen = <bool>[];
      container.listen(
        orderingOwnBranchesOnlyProvider,
        (_, next) => seen.add(next),
        fireImmediately: true,
      );

      expect(seen, [true]);
      settings.flip(false);
      expect(container.read(orderingOwnBranchesOnlyProvider), isFalse);
      expect(seen.last, isFalse);
      settings.flip(true);
      expect(container.read(orderingOwnBranchesOnlyProvider), isTrue);
    });
  });
}
