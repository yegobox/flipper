import 'dart:async';

import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';

export 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone;

OverlayEntry? _shown;
Timer? _timer;

void _close() {
  _timer?.cancel();
  _timer = null;
  final entry = _shown;
  _shown = null;
  // Not only when `mounted`: that is false until the frame after the insert,
  // and a second toast in the same frame would leave this one up for good.
  entry?.remove();
}

/// Shows [message] as Flipper's message card in the nearest overlay, for
/// screens that may have no Scaffold. It replaces the one on screen.
void showToast(
  BuildContext context,
  String message, {
  FlipperMessageTone tone = FlipperMessageTone.info,
}) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  _close();
  final entry = _shown = OverlayEntry(
    builder: (_) => FlipperMessagePosition(
      child: FlipperMessageCard(title: message, tone: tone, onClose: _close),
    ),
  );
  overlay.insert(entry);
  _timer = Timer(const Duration(seconds: 5), _close);
}
