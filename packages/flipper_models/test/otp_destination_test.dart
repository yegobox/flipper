import 'package:flipper_models/helpers/otp_destination.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('maskOtpDestination', () {
    test('masks the phone the server sent the code to', () {
      expect(
        maskOtpDestination({
          'requiresOtp': true,
          'phoneNumber': '250788123456',
        }),
        '+250 ••• ••• 456',
      );
    });

    test('uses the real country code, not the first three digits', () {
      expect(maskOtpPhone('447911123789'), '+44 ••• ••• 789');
      expect(maskOtpPhone('+14155550199'), '+1 ••• ••• 199');
    });

    test('an unknown country code shows only the last digits', () {
      expect(maskOtpPhone('9997911123789'), '••• ••• 789');
    });

    test('a leading + or spaces change nothing', () {
      expect(maskOtpPhone('+250 788 123 456'), '+250 ••• ••• 456');
    });

    test('masks the email the server sent the code to', () {
      expect(
        maskOtpDestination({'requiresOtp': true, 'email': 'richard@gmail.com'}),
        'r•••@g•••.com',
      );
    });

    test('keeps only the last label of a multi-part domain', () {
      expect(maskOtpEmail('a@mail.example.co.rw'), 'a•••@m•••.rw');
    });

    test('a domain without a dot still masks', () {
      expect(maskOtpEmail('a@localhost'), 'a•••@l•••');
    });

    test('email wins when the reply carries both', () {
      expect(
        maskOtpDestination({'email': 'x@y.com', 'phoneNumber': '250788123456'}),
        'x•••@y•••.com',
      );
    });

    test('falls back to the phone when the email is malformed', () {
      expect(
        maskOtpDestination({
          'email': 'not-an-email',
          'phoneNumber': '250788123456',
        }),
        '+250 ••• ••• 456',
      );
    });

    test('null when the reply names no destination', () {
      expect(maskOtpDestination({'requiresOtp': true}), isNull);
      expect(maskOtpDestination(null), isNull);
    });

    test('null for values too short or malformed to mask', () {
      expect(maskOtpPhone('12345'), isNull);
      expect(maskOtpEmail('@gmail.com'), isNull);
      expect(maskOtpEmail('a@'), isNull);
      expect(maskOtpEmail('a@b@c.com'), isNull);
      expect(maskOtpDestination({'phoneNumber': 42}), isNull);
    });
  });
}
