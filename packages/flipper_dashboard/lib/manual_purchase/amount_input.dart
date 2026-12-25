import 'package:intl/intl.dart';

final _editFormat = NumberFormat('0.######');
// Below six decimals, where the format above would read 0.
final _tinyFormat = NumberFormat('0.###############');
final _thousands = RegExp(r'^\d{1,3}(,\d{3})+$');

/// Reads an amount or quantity typed by the owner. A comma is a thousands
/// separator when it groups digits in threes ("2,500", "12,500,000"),
/// otherwise a decimal comma ("2,5"). Unreadable input is 0, and so are "NaN"
/// and "Infinity", which Dart would parse.
double parseAmount(String raw) {
  var s = raw.trim().replaceAll(RegExp(r'\s'), '');
  if (s.isEmpty) return 0;
  if (s.contains('.') || _thousands.hasMatch(s)) {
    s = s.replaceAll(',', '');
  } else if (','.allMatches(s).length == 1) {
    s = s.replaceAll(',', '.');
  }
  final value = double.tryParse(s) ?? 0;
  return value.isFinite ? value : 0;
}

/// [value] for an edit field: full precision, no grouping, so saving it
/// again does not round it.
String formatAmountForEdit(num value) =>
    (value != 0 && value.abs() < 0.000001 ? _tinyFormat : _editFormat).format(
      value,
    );
