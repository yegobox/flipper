import 'package:flipper_models/helperModels/signup_countries.dart';

/// Where the sign-in code went, masked for the OTP screen.
///
/// The PIN login reply (`POST /v2/api/login/pin`) carries either `email` or
/// `phoneNumber`, in full. The screen only needs enough to recognise it:
/// `+250 ••• ••• 456` or `r•••@g•••.com`. Returns null when the reply names
/// neither, so the caller falls back to generic wording.
String? maskOtpDestination(Map<String, dynamic>? reply) {
  if (reply == null) return null;
  final email = reply['email'];
  if (email is String) {
    final masked = maskOtpEmail(email);
    if (masked != null) return masked;
  }
  final phone = reply['phoneNumber'];
  if (phone is String) return maskOtpPhone(phone);
  return null;
}

/// `250788123456` → `+250 ••• ••• 456`, `447911123789` → `+44 ••• ••• 789`.
///
/// The country code comes from the signup dial-code table (longest match), so
/// `+1` and `+44` numbers aren't cut at three digits. An unknown code shows
/// only the last digits. Null when there are too few digits to hide anything.
String? maskOtpPhone(String raw) {
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length < 7) return null;
  final tail = digits.substring(digits.length - 3);
  final dialCode = matchLeadingDialCode('+$digits');
  return dialCode == null ? '••• ••• $tail' : '$dialCode ••• ••• $tail';
}

/// `richard@gmail.com` → `r•••@g•••.com`. Null when it isn't an address.
String? maskOtpEmail(String raw) {
  final value = raw.trim();
  final at = value.indexOf('@');
  if (at <= 0 || at != value.lastIndexOf('@') || at == value.length - 1) {
    return null;
  }
  final local = value.substring(0, at);
  final domain = value.substring(at + 1);
  final dot = domain.lastIndexOf('.');
  final host = dot > 0 ? domain.substring(0, dot) : domain;
  final tld = dot > 0 ? domain.substring(dot) : '';
  if (host.isEmpty) return null;
  return '${local[0]}•••@${host[0]}•••$tld';
}
