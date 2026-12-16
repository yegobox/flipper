import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';

/// Tells the cashier RRA signed a copy or refund that did not print, and
/// offers Print again: [printAgain] prints the receipt RRA signed and never
/// asks RRA for another, which tapping Print copy or Refund again would.
Future<void> showReceiptSignedNotPrintedDialog(
  BuildContext context, {
  required Future<void> Function() printAgain,
}) => showDialog<void>(
  context: context,
  builder: (_) => ReceiptSignedNotPrintedDialog(printAgain: printAgain),
);

class ReceiptSignedNotPrintedDialog extends StatefulWidget {
  const ReceiptSignedNotPrintedDialog({super.key, required this.printAgain});

  final Future<void> Function() printAgain;

  @override
  State<ReceiptSignedNotPrintedDialog> createState() =>
      _ReceiptSignedNotPrintedDialogState();
}

class _ReceiptSignedNotPrintedDialogState
    extends State<ReceiptSignedNotPrintedDialog> {
  bool _printing = false;
  String? _error;

  Future<void> _printAgain() async {
    if (_printing) return;
    setState(() {
      _printing = true;
      _error = null;
    });
    try {
      await widget.printAgain();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      // Still signed: the cashier can try printing again, or close.
      if (mounted) {
        setState(() {
          _printing = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final error = _error;
    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.receiptSignedNotPrinted),
          if (error != null) ...[
            const SizedBox(height: 12),
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _printing ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
        FilledButton(
          onPressed: _printing ? null : _printAgain,
          child: _printing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.receiptPrintAgain),
        ),
      ],
    );
  }
}
