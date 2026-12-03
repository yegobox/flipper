// The fake store other tests run on: a predicate it cannot read must fail the
// test, never quietly match nothing.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/fake_ditto_test.dart

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ditto.dart';

void main() {
  late FakeDitto ditto;

  setUp(() {
    ditto = FakeDitto();
    ditto.store
      ..seed('transactions', {'_id': 'zero', 'subTotal': 0})
      ..seed('transactions', {'_id': 'sale', 'subTotal': 500});
  });

  Future<List<String>> ids(String where) async {
    final result = await ditto.store.execute(
      'SELECT * FROM transactions WHERE $where',
    );
    return [for (final item in result.items) item.value['_id'] as String];
  }

  test('`>` compares numbers', () async {
    expect(await ids('subTotal > 0'), ['sale']);
  });

  test('`>=` is unsupported and says so', () async {
    await expectLater(ids('subTotal >= 0'), throwsUnsupportedError);
  });

  test('failOnTimes fails that many statements, then clears failOn', () async {
    ditto.store
      ..failOn = 'subTotal'
      ..failOnTimes = 1;

    await expectLater(
      ids('subTotal > 0'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('subTotal'),
        ),
      ),
    );
    expect(ditto.store.failOn, isNull);
    expect(await ids('subTotal > 0'), ['sale']);
  });
}
