import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a reply without resultCd/resultMsg is a failure, not a cast error', () {
    final r = RwApiResponse.fromJson(<String, dynamic>{});
    expect(r.resultCd, '999');
    expect(r.resultMsg, isNotEmpty);
  });

  test('uses message/error when resultMsg is missing', () {
    final r = RwApiResponse.fromJson({'message': 'Bad gateway'});
    expect(r.resultCd, '999');
    expect(r.resultMsg, 'Bad gateway');
  });

  test('null resultMsg with a real code keeps the code', () {
    final r = RwApiResponse.fromJson({'resultCd': '000', 'resultMsg': null});
    expect(r.resultCd, '000');
  });

  test('a normal reply is unchanged', () {
    final r = RwApiResponse.fromJson({
      'resultCd': '001',
      'resultMsg': 'Invalid',
      'resultDt': '20260101',
    });
    expect(
      (r.resultCd, r.resultMsg, r.resultDt),
      ('001', 'Invalid', '20260101'),
    );
  });

  test('a blank message does not hide a real error', () {
    final r = RwApiResponse.fromJson({
      'message': '  ',
      'error': '',
      'detail': ' Bad gateway ',
    });
    expect(r.resultMsg, 'Bad gateway');
  });

  test('isNoReply is true only for a reply without a code', () {
    expect(RwApiResponse.fromJson(<String, dynamic>{}).isNoReply, isTrue);
    expect(
      RwApiResponse.fromJson({'resultCd': '000', 'resultMsg': 'ok'}).isNoReply,
      isFalse,
    );
  });

  test('throwIfNotOk passes 000 and throws on anything else', () {
    RwApiResponse(resultCd: '000', resultMsg: 'ok').throwIfNotOk('saveItems');
    expect(
      () => RwApiResponse.fromJson(
        <String, dynamic>{},
      ).throwIfNotOk('saveStockMaster'),
      throwsA(
        predicate(
          (e) =>
              e.toString().contains('saveStockMaster') &&
              e.toString().contains('999'),
        ),
      ),
    );
    expect(
      () => RwApiResponse(
        resultCd: '901',
        resultMsg: 'bad',
      ).throwIfNotOk('saveItems'),
      throwsException,
    );
  });
}
