import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_localize/flipper_localize.dart';

/// Lower-cases [text] and drops the accents French and Swahili users may or
/// may not type, so "parametres" finds "Paramètres".
///
/// Combining marks (U+0300–U+036F) are dropped too, so a decomposed
/// "espe\u0300ces" (pasted from some keyboards and PDFs) folds like the
/// precomposed "espèces". Dart has no NFC normaliser built in.
String foldForSearch(String text) {
  const from = 'àâäáãåçéèêëíìîïñóòôöõúùûüýÿœæ';
  const to = 'aaaaaaceeeeiiiinooooouuuuyyoa';
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    if (rune >= 0x0300 && rune <= 0x036F) continue;
    final ch = String.fromCharCode(rune);
    final i = from.indexOf(ch);
    out.write(i < 0 ? ch : to[i]);
  }
  return out.toString();
}

/// How well an entry matched; lower is better.
enum _Rank { titleStart, titleWord, title, keyword, subtitle, place }

/// The entries matching [query], best first.
///
/// Every word of the query must appear somewhere: the title, subtitle,
/// keywords, group or category, in the current locale or in [fallback]
/// (English), because people type "VAT" or "PIN" whatever language the till
/// is in. Ties keep catalog order.
List<SettingsEntry> searchSettings(
  Iterable<SettingsEntry> entries,
  String query,
  FlipperAppLocalizations l10n, {
  FlipperAppLocalizations? fallback,
}) {
  final words = foldForSearch(
    query,
  ).split(RegExp(r'[\s,]+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return entries.toList();

  final locales = [l10n, if (fallback != null && fallback != l10n) fallback];
  final scored = <(SettingsEntry, int, int)>[];
  var order = 0;
  for (final entry in entries) {
    final rank = _rank(entry, words, locales);
    if (rank != null) scored.add((entry, rank.index, order));
    order++;
  }
  scored.sort((a, b) {
    final byRank = a.$2.compareTo(b.$2);
    return byRank != 0 ? byRank : a.$3.compareTo(b.$3);
  });
  return [for (final s in scored) s.$1];
}

_Rank? _rank(
  SettingsEntry entry,
  List<String> words,
  List<FlipperAppLocalizations> locales,
) {
  final fields = <_Rank, List<String>>{
    for (final rank in _Rank.values) rank: <String>[],
  };
  for (final l in locales) {
    final title = foldForSearch(entry.title(l));
    fields[_Rank.title]!.add(title);
    if (entry.keywords != null) {
      fields[_Rank.keyword]!.add(foldForSearch(entry.keywords!(l)));
    }
    if (entry.subtitle != null) {
      fields[_Rank.subtitle]!.add(foldForSearch(entry.subtitle!(l)));
    }
    fields[_Rank.place]!.add(foldForSearch(entry.breadcrumb(l)));
  }

  // Every word must match some field.
  final all = fields.values.expand((f) => f).join('\n');
  if (!words.every(all.contains)) return null;

  final first = words.first;
  final titles = fields[_Rank.title]!;
  if (titles.any((t) => t.startsWith(first))) return _Rank.titleStart;
  if (titles.any(
    (t) => t
        .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
        .any((w) => w.startsWith(first)),
  )) {
    return _Rank.titleWord;
  }
  for (final rank in [
    _Rank.title,
    _Rank.keyword,
    _Rank.subtitle,
    _Rank.place,
  ]) {
    if (fields[rank]!.any((f) => f.contains(first))) return rank;
  }
  return _Rank.place;
}
