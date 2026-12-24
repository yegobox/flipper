import 'package:flipper_models/domain/party/party_validation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validatePartyName', () {
    test('requires a value with type-specific message', () {
      expect(
        validatePartyName(null, isBusiness: true),
        'Business name is required',
      );
      expect(
        validatePartyName('  ', isBusiness: true),
        'Business name is required',
      );
      expect(validatePartyName(null, isBusiness: false), 'Name is required');
      expect(validatePartyName('', isBusiness: false), 'Name is required');
    });

    test('accepts non-empty names', () {
      expect(validatePartyName('Kigali Traders', isBusiness: true), isNull);
      expect(validatePartyName('Jean', isBusiness: false), isNull);
    });
  });

  group('validatePartyPhone', () {
    test('requires a value', () {
      expect(validatePartyPhone(null), 'Phone number is required');
      expect(validatePartyPhone('  '), 'Phone number is required');
    });

    test('accepts any non-empty value', () {
      expect(validatePartyPhone('0788123456'), isNull);
    });
  });

  group('validatePartyEmail', () {
    test('is optional', () {
      expect(validatePartyEmail(null), isNull);
      expect(validatePartyEmail(''), isNull);
    });

    test('rejects malformed addresses', () {
      expect(
        validatePartyEmail('not-an-email'),
        'Please enter a valid email address',
      );
    });

    test('accepts valid addresses', () {
      expect(validatePartyEmail('jean@example.com'), isNull);
    });
  });

  group('validatePartyTin', () {
    test('is optional', () {
      expect(validatePartyTin(null), isNull);
      expect(validatePartyTin(''), isNull);
      expect(validatePartyTin('   '), isNull);
    });

    test('rejects non-digits', () {
      expect(validatePartyTin('12345678a'), 'TIN should contain only digits');
    });

    test('rejects wrong length', () {
      expect(validatePartyTin('12345678'), 'TIN must be 9 digits');
      expect(validatePartyTin('1234567890'), 'TIN must be 9 digits');
    });

    test('accepts exactly 9 digits', () {
      expect(validatePartyTin('123456789'), isNull);
      expect(validatePartyTin(' 123456789 '), isNull);
    });
  });

  group('normalizeCustNo', () {
    test('strips a single leading zero', () {
      expect(normalizeCustNo('0788123456'), '788123456');
    });

    test('passes through numbers without leading zero', () {
      expect(normalizeCustNo('788123456'), '788123456');
      expect(normalizeCustNo('+250788123456'), '+250788123456');
    });

    test('handles null', () {
      expect(normalizeCustNo(null), isNull);
    });
  });

  group('normalizePartyPhone', () {
    test('strips non-digits and leading zero', () {
      expect(normalizePartyPhone('0783054874'), '783054874');
      expect(normalizePartyPhone(' 783-054-874 '), '783054874');
    });

    test('strips Rwanda country code', () {
      expect(normalizePartyPhone('+250783054874'), '783054874');
      expect(normalizePartyPhone('250783054874'), '783054874');
    });

    test('treats format variants as equal via partyPhonesMatch', () {
      expect(partyPhonesMatch('0783054874', '783054874'), isTrue);
      expect(partyPhonesMatch('+250783054874', '0783054874'), isTrue);
      expect(partyPhonesMatch('783054874', '799999999'), isFalse);
      expect(partyPhonesMatch('', '783054874'), isFalse);
      expect(partyPhonesMatch(null, '783054874'), isFalse);
    });
  });

  group('rraBuyerTin', () {
    test('a real TIN passes', () {
      expect(rraBuyerTin('122010961'), '122010961');
      expect(rraBuyerTin(' 999909695 '), '999909695');
      expect(rraBuyerTin('122010961', phone: '0783054874'), '122010961');
    });

    test('a phone saved as the TIN is no TIN', () {
      // The customer from the field report: TIN field held her phone.
      expect(rraBuyerTin('783054874'), isNull);
      expect(rraBuyerTin('783054874', phone: '0783054874'), isNull);
      expect(rraBuyerTin('722123456'), isNull);
      // Not mobile-shaped, but it is this customer's phone.
      expect(rraBuyerTin('112345678', phone: '+250112345678'), isNull);
      // The sale's phone counts too, whichever of the two holds it.
      expect(
        rraBuyerTin('112345678', phone: '0788000000', otherPhone: '112345678'),
        isNull,
      );
      expect(
        rraBuyerTin('122010961', phone: '0788000000', otherPhone: '0722000000'),
        '122010961',
      );
    });

    test('blank or malformed values are no TIN', () {
      for (final v in [null, '', '  ', '12345678', '1234567890', '12345678a']) {
        expect(rraBuyerTin(v), isNull, reason: '$v');
      }
    });
  });

  group('rraCustomerMobile', () {
    test('a Rwandan mobile always goes out as 07XXXXXXXX', () {
      for (final phone in [
        '788123456',
        '0788123456',
        '250788123456',
        '+250788123456',
        '+250 788 123 456',
        '0788-123-456',
        '+250 (0) 788.123.456',
        '2500788123456',
        '00250788123456',
      ]) {
        expect(rraCustomerMobile(phone), '0788123456', reason: phone);
      }
      for (final prefix in ['72', '73', '78', '79']) {
        expect(rraCustomerMobile('${prefix}1234567'), '0${prefix}1234567');
      }
    });

    test('anything else is returned exactly as it came in', () {
      expect(rraCustomerMobile(null), isNull);
      for (final phone in [
        '',
        ' ',
        '+254 712 345 678',
        '254712345678',
        '0252123456',
        '710123456',
        '78812',
        '07881234567',
        'Walk-in Customer',
      ]) {
        expect(rraCustomerMobile(phone), phone);
      }
    });
  });
}
