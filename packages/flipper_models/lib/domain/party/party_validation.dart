/// Pure validation + normalization rules for customers/suppliers ("parties").
///
/// Shared by the POS app (flipper_dashboard `AddCustomer` form) and the web
/// app (flipper_web Books contacts form) so both enforce identical rules.
/// Keep this file pure Dart — no ProxyService, Brick, or Flutter imports —
/// so it stays importable from the wasm-compiled web app.
library;

import 'package:email_validator/email_validator.dart';

/// Name is required; message wording depends on the party type.
String? validatePartyName(String? value, {required bool isBusiness}) {
  if (value == null || value.trim().isEmpty) {
    return isBusiness ? 'Business name is required' : 'Name is required';
  }
  return null;
}

/// Phone is required.
String? validatePartyPhone(String? value) {
  if (value == null || value.trim().isEmpty) {
    return 'Phone number is required';
  }
  return null;
}

/// Email is optional; when provided it must be a valid address.
String? validatePartyEmail(String? value) {
  if (value != null && value.isNotEmpty && !EmailValidator.validate(value)) {
    return 'Please enter a valid email address';
  }
  return null;
}

/// TIN is optional; when provided it must be exactly 9 digits (RRA rule).
String? validatePartyTin(String? value) {
  if (value != null && value.trim().isNotEmpty) {
    final trimmedValue = value.trim();
    if (!RegExp(r'^\d+$').hasMatch(trimmedValue)) {
      return 'TIN should contain only digits';
    }
    if (trimmedValue.length != 9) {
      return 'TIN must be 9 digits';
    }
  }
  return null;
}

/// Customer number derivation used by the `customers` store: the phone
/// number without its leading zero (RRA compatibility). Mirrors the
/// `Customer` model constructor in supabase_models exactly.
String? normalizeCustNo(String? telNo) {
  if (telNo != null && telNo.startsWith('0')) return telNo.substring(1);
  return telNo;
}

/// Digits-only local subscriber number for duplicate matching.
///
/// Strips non-digits, a leading Rwanda country code (`250`), and a leading
/// `0` so `0783…`, `+250783…`, and `783…` compare equal.
String normalizePartyPhone(String? phone) {
  if (phone == null) return '';
  var digits = phone.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return '';
  if (digits.startsWith('250') && digits.length >= 12) {
    digits = digits.substring(3);
  }
  if (digits.startsWith('0') && digits.length > 1) {
    digits = digits.substring(1);
  }
  return digits;
}

/// True when both phones normalize to the same non-empty subscriber number.
bool partyPhonesMatch(String? a, String? b) {
  final na = normalizePartyPhone(a);
  final nb = normalizePartyPhone(b);
  if (na.isEmpty || nb.isEmpty) return false;
  return na == nb;
}

/// Rwandan mobile numbers without the leading 0 (MTN 78/79, Airtel 72/73):
/// nine digits, so they pass a plain length check for a TIN.
final _rwMobileWithoutZero = RegExp(r'^7[2389]\d{7}$');

/// A Rwandan mobile number however it was typed or saved: with or without the
/// leading 0, `250`, `+250` or `00250`.
final _rwMobileAnyForm = RegExp(r'^(?:\+?250|00250)?0?(7[2389]\d{7})$');

/// The buyer phone as saveSales sends it (`receipt.custMblNo`).
///
/// A Rwandan mobile always goes out as `07XXXXXXXX`: RRA's VAT reward goes to
/// the phone on the invoice, and the printed receipt already shows the 0, so a
/// phone sent without it looked right on paper only. Anything else (null,
/// empty, foreign, landline, unfinished) is returned exactly as it came in.
String? rraCustomerMobile(String? phone) {
  if (phone == null) return null;
  final compact = phone.replaceAll(RegExp(r'[\s\-().]'), '');
  final local = _rwMobileAnyForm.firstMatch(compact)?.group(1);
  return local == null ? phone : '0$local';
}

/// The buyer's TIN when [tin] is one RRA will accept, else null.
///
/// Customers made through `PartyDraft` used to get `tin ?? phone`, so many
/// have their phone saved as the TIN. That is not a TIN: RRA rejects it
/// ("Must be a valid TIN") and it must never make a sale, refund or copy ask
/// for a purchase code. A value that is not 9 digits, is the customer's own
/// [phone] (or the sale's, [otherPhone]), or is shaped like a Rwandan mobile
/// number counts as no TIN. Pay and RWTax pass both phones, so the prompt and
/// the saveSales payload always agree on whether the buyer has a TIN.
String? rraBuyerTin(String? tin, {String? phone, String? otherPhone}) {
  final t = tin?.trim() ?? '';
  if (!RegExp(r'^\d{9}$').hasMatch(t)) return null;
  if (_rwMobileWithoutZero.hasMatch(t)) return null;
  if (partyPhonesMatch(t, phone) || partyPhonesMatch(t, otherPhone)) {
    return null;
  }
  return t;
}
