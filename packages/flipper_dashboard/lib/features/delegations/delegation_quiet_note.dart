import 'dart:async';

import 'package:flipper_dashboard/theme/pos_tokens.dart';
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
  Widget build(BuildContext context) => Positioned(
    left: 16,
    right: 16,
    bottom: MediaQuery.paddingOf(context).bottom + 20,
    child: IgnorePointer(
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Material(
          color: PosTokens.ink1,
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.check_rounded, size: 18, color: Colors.white),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PosTokens.body.copyWith(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
