import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';

/// Asks for the buyer's RRA purchase code. The one dialog for refunds,
/// copies and sales: app font, brand-blue primary, `PosTokens` look.
///
/// Two modes:
/// * **Plain** (no [onSubmit]): pops the trimmed code, or null on Cancel.
///   Use [PurchaseCodeDialog.show].
/// * **Action** ([onSubmit] given): Submit runs [onSubmit] with the trimmed
///   code while the button shows a spinner. A thrown error is shown under the
///   field and the dialog stays open. The dialog never pops itself in this
///   mode: [onSubmit] (or whatever it calls) closes it on success. Cancel
///   calls [onSkip] when given, else pops null.
class PurchaseCodeDialog extends StatefulWidget {
  const PurchaseCodeDialog({super.key, this.onSubmit, this.onSkip});

  final Future<void> Function(String code)? onSubmit;
  final Future<void> Function()? onSkip;

  static Future<String?> show(
    BuildContext context, {
    Future<void> Function(String code)? onSubmit,
    Future<void> Function()? onSkip,
    bool barrierDismissible = true,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (_) => PurchaseCodeDialog(onSubmit: onSubmit, onSkip: onSkip),
    );
  }

  @override
  State<PurchaseCodeDialog> createState() => _PurchaseCodeDialogState();
}

class _PurchaseCodeDialogState extends State<PurchaseCodeDialog> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _code.text.trim();
    if (code.isEmpty || _busy) return;
    final action = widget.onSubmit;
    if (action == null) {
      Navigator.of(context).pop(code);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action(code);
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.toString().replaceFirst(
          RegExp(r'^\w*Exception:\s*'),
          '',
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    if (_busy) return;
    final skip = widget.onSkip;
    if (skip == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _busy = true);
    try {
      await skip();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: PosTokens.lineStrong),
    );
    final canSubmit = _code.text.trim().isNotEmpty && !_busy;
    return Dialog(
      backgroundColor: PosTokens.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.refundEnterPurchaseCodeTitle,
                style: PosTokens.pageTitle,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _code,
                autofocus: true,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => _submit(),
                style: PosTokens.body.copyWith(fontSize: 15),
                decoration: InputDecoration(
                  hintText: l10n.refundEnterPurchaseCodeHint,
                  hintStyle: PosTokens.body.copyWith(
                    fontSize: 15,
                    color: PosTokens.ink4,
                  ),
                  errorText: _error,
                  errorMaxLines: 3,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 13,
                    horizontal: 14,
                  ),
                  border: border,
                  enabledBorder: border,
                  focusedBorder: border.copyWith(
                    borderSide: const BorderSide(
                      color: PosTokens.blue,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : _cancel,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: PosTokens.blue,
                        backgroundColor: PosTokens.blueTint,
                        side: const BorderSide(color: PosTokens.blue),
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(
                        l10n.cancel,
                        style: PosTokens.bodyStrong.copyWith(
                          color: PosTokens.blue,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: canSubmit ? _submit : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: PosTokens.blue,
                        disabledBackgroundColor: PosTokens.blue.withValues(
                          alpha: 0.4,
                        ),
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              l10n.submit,
                              style: PosTokens.bodyStrong.copyWith(
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
