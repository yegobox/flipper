import 'package:flipper_models/delegation/delegation_mode.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_models/brick/repository/local_storage.dart';

// flutter test test/delegation/delegation_mode_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferenceStorage box;
  setUp(() => box = SharedPreferenceStorage());

  test('a computer prints its own receipts until someone chooses', () {
    expect(DelegationMode.of(box), DelegationMode.printHere);
  });

  test('a computer with the old switch on keeps signing elsewhere', () async {
    await box.writeBool(key: 'enableTransactionDelegation', value: true);
    expect(DelegationMode.of(box), DelegationMode.signAndPrint);
  });

  test('each choice is kept, and only one of them signs elsewhere', () async {
    for (final mode in [...DelegationMode.values, DelegationMode.printHere]) {
      await mode.save(box);
      expect(DelegationMode.of(box), mode);
      expect(
        box.readBool(key: 'enableTransactionDelegation'),
        mode == DelegationMode.signAndPrint,
      );
    }
  });

  test(
    'in local mode no other computer can print, whatever was chosen',
    () async {
      addTearDown(() => LocalMode.debugSet(false));
      await DelegationMode.printOnly.save(box);
      LocalMode.debugSet(true);
      expect(DelegationMode.of(box), DelegationMode.printHere);
    },
  );
}
