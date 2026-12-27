import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';

export 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone;

/// Shows [message] as Flipper's message card in the nearest overlay, for
/// screens that may have no Scaffold.
void showToast(
  BuildContext context,
  String message, {
  FlipperMessageTone tone = FlipperMessageTone.info,
}) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  late final OverlayEntry entry;
  void close() {
    if (entry.mounted) entry.remove();
  }

  entry = OverlayEntry(
    builder: (_) => FlipperMessagePosition(
      child: FlipperMessageCard(title: message, tone: tone, onClose: close),
    ),
  );
  overlay.insert(entry);
  Future.delayed(const Duration(seconds: 5), close);
}
