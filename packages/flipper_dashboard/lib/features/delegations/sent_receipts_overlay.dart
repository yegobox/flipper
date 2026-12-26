import 'package:flipper_dashboard/features/delegations/sent_receipt_card.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flutter/material.dart';

/// The receipts this device just sent to another computer, above every screen
/// so Pay never waits for them.
class SentReceiptsOverlay {
  SentReceiptsOverlay(this._overlay);

  /// The app's navigator overlay, once there is one.
  final OverlayState? Function() _overlay;

  /// Older ones are still on the Print Delegation screen. One that could not
  /// be sent is nowhere else, so it stays and shows once there is room.
  static const _most = 3;

  final _receipts = ValueNotifier<List<ReceiptSentAwayEvent>>(const []);
  OverlayEntry? _entry;

  void add(ReceiptSentAwayEvent receipt) {
    final overlay = _overlay();
    if (overlay == null) return;
    final id = receipt.jobId;
    final others = [
      for (final r in _receipts.value)
        // A sale and its refund share one job; only the last one counts.
        if (id == null || r.jobId != id) r,
    ];
    _receipts.value = [
      receipt,
      for (final (i, r) in others.indexed)
        if (r.jobId == null || i < _most - 1) r,
    ];
    if (_entry == null) {
      _entry = OverlayEntry(builder: (_) => _Cards(_receipts, _remove));
      overlay.insert(_entry!);
    }
  }

  void _remove(ReceiptSentAwayEvent receipt) {
    _receipts.value = [
      for (final r in _receipts.value)
        if (!identical(r, receipt)) r,
    ];
    if (_receipts.value.isEmpty) _hide();
  }

  void _hide() {
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }

  void dispose() {
    _hide();
    _receipts.dispose();
  }
}

class _Cards extends StatelessWidget {
  const _Cards(this.receipts, this.onClose);

  final ValueNotifier<List<ReceiptSentAwayEvent>> receipts;
  final ValueChanged<ReceiptSentAwayEvent> onClose;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Out of the way of Pay, which is at the bottom right on a computer and at
    // the bottom on a phone.
    final isPhone = media.size.width < 600;
    return Positioned(
      left: 16,
      top: isPhone ? media.padding.top + 8 : null,
      bottom: isPhone ? null : media.padding.bottom + 20,
      width: isPhone ? media.size.width - 32 : 380,
      child: ValueListenableBuilder(
        valueListenable: receipts,
        builder: (context, shown, _) => Column(
          mainAxisSize: MainAxisSize.min,
          verticalDirection: isPhone
              ? VerticalDirection.down
              : VerticalDirection.up,
          spacing: 8,
          children: [
            for (final receipt in shown.take(SentReceiptsOverlay._most))
              SentReceiptCard(
                key: ObjectKey(receipt),
                receipt: receipt,
                onClose: () => onClose(receipt),
              ),
          ],
        ),
      ),
    );
  }
}
