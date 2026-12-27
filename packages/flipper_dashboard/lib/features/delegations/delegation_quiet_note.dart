import 'dart:async';

import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';

/// One line in the corner that says something went well. It takes no clicks
/// and leaves by itself; a newer one takes its place.
class DelegationQuietNote {
  OverlayEntry? _entry;
  Timer? _leave;

  void show(OverlayState overlay, String text) {
    hide();
    _entry = OverlayEntry(builder: (_) => _Note(text));
    overlay.insert(_entry!);
    _leave = Timer(const Duration(seconds: 4), hide);
  }

  void hide() {
    _leave?.cancel();
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: FlipperMessagePosition(
      child: FlipperMessageCard(title: text, tone: FlipperMessageTone.success),
    ),
  );
}
