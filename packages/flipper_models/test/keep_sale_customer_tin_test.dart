import 'package:flipper_models/helperModels/sale_completion_helpers.dart';
import 'package:test/test.dart';

// dart test test/keep_sale_customer_tin_test.dart
void main() {
  group('keepSaleCustomerTin', () {
    test(
      'a failed customer lookup keeps the sale TIN (receipt printed none)',
      () {
        expect(
          keepSaleCustomerTin(passedTin: null, saleTin: '102331697'),
          '102331697',
        );
        expect(
          keepSaleCustomerTin(passedTin: '  ', saleTin: '102331697'),
          '102331697',
        );
      },
    );

    test('a passed TIN wins', () {
      expect(
        keepSaleCustomerTin(passedTin: '111111111', saleTin: '102331697'),
        '111111111',
      );
    });

    test('no TIN anywhere stays null (walk-in)', () {
      expect(keepSaleCustomerTin(passedTin: null, saleTin: null), isNull);
      expect(keepSaleCustomerTin(passedTin: '', saleTin: ' '), isNull);
    });
  });
}
