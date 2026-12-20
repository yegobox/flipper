// Shared by the Bar widget tests that lay out a whole screen.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:google_fonts/google_fonts.dart';

/// The default test font draws every glyph as a full square, which makes
/// text several times wider than it is, so the desk's payment panel would
/// overflow. Load the fonts the screens really use (Outfit and JetBrains
/// Mono through google_fonts, Roboto for Material defaults); widths then
/// mean something, and any overflow, the new header's included, fails.
Future<void> loadBarRealFonts() async {
  GoogleFonts.config.allowRuntimeFetching = false;
  final root =
      Platform.environment['FLUTTER_ROOT'] ??
      File(
        Platform.resolvedExecutable,
      ).parent.parent.parent.parent.parent.parent.path;
  Future<void> load(String family, Iterable<String> paths) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final bytes = File(path).readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  final material = '$root/bin/cache/artifacts/material_fonts';
  await load('Roboto', [
    for (final w in ['Regular', 'Medium', 'Bold']) '$material/Roboto-$w.ttf',
  ]);
  await load('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);

  // google_fonts asks for one family per weight ("Outfit_700"); the bundled
  // files are the app's own (apps/flipper/google_fonts).
  const bundled = '../../apps/flipper/google_fonts';
  const weights = [
    (FontWeight.w100, 'Thin'),
    (FontWeight.w200, 'ExtraLight'),
    (FontWeight.w300, 'Light'),
    (FontWeight.w400, 'Regular'),
    (FontWeight.w500, 'Medium'),
    (FontWeight.w600, 'SemiBold'),
    (FontWeight.w700, 'Bold'),
    (FontWeight.w800, 'ExtraBold'),
  ];
  for (final (weight, name) in weights) {
    await load(GoogleFonts.outfit(fontWeight: weight).fontFamily!, [
      '$bundled/Outfit-$name.ttf',
    ]);
    await load(GoogleFonts.jetBrainsMono(fontWeight: weight).fontFamily!, [
      '$bundled/JetBrainsMono-$name.ttf',
    ]);
  }
}
