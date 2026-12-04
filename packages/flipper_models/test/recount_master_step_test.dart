import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/sync/utils/recount_master_step.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<bool> run(Future<RwApiResponse> Function() call, List<int> calls) =>
      recountMasterStep(() {
        calls.add(1);
        return call();
      }, variantName: 'Tea');

  test('an accepted master returns true', () async {
    final calls = <int>[];
    expect(
      await run(
        () async => RwApiResponse(resultCd: '000', resultMsg: 'ok'),
        calls,
      ),
      isTrue,
    );
    expect(calls, hasLength(1));
  });

  test('a refused or empty reply never throws and is not retried', () async {
    for (final resp in [
      RwApiResponse(resultCd: '001', resultMsg: 'Missing TIN number'),
      RwApiResponse.fromJson(<String, dynamic>{}),
    ]) {
      final calls = <int>[];
      expect(await run(() async => resp, calls), isFalse);
      // One call: the stock I/O that came before is never repeated by us.
      expect(calls, hasLength(1));
    }
  });

  test('a thrown error never escapes (no retry, no double post)', () async {
    final calls = <int>[];
    expect(await run(() async => throw Exception('socket'), calls), isFalse);
    expect(calls, hasLength(1));
  });
}
