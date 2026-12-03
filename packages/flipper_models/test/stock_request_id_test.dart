import 'package:flipper_models/sync/utils/stock_request_id.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a caller\'s own id is kept, so a retry lands on the same request', () {
    expect(stockRequestId('req-draft-1'), 'req-draft-1');
  });

  test('with no id, each request gets a fresh one', () {
    final a = stockRequestId(null);
    final b = stockRequestId(null);
    expect(a, isNotEmpty);
    expect(a, isNot(b));
  });
}
