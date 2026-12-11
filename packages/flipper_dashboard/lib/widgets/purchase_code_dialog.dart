import 'package:flipper_dashboard/PurchaseCodeForm.dart';
import 'package:flutter_form_bloc/flutter_form_bloc.dart';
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
///
/// A caller whose work runs elsewhere (a form bloc) passes [busy] and
/// [errorText] from its own state instead.
///
/// While [onSubmit] or [onSkip] runs, both buttons are disabled and the back
/// button and barrier do nothing, so a sale is never signed twice and never
/// left signing behind a closed dialog. Each ends the busy state when it
/// returns or throws.
class PurchaseCodeDialog extends StatefulWidget {
  const PurchaseCodeDialog({
    super.key,
    this.onSubmit,
    this.onSkip,
    this.onChanged,
    this.busy = false,
    this.errorText,
    this.cancelWhileBusy = false,
  });

  final Future<void> Function(String code)? onSubmit;
  final Future<void> Function()? onSkip;
  final ValueChanged<String>? onChanged;

  /// Work the caller runs is in progress: spinner, field and Submit off.
  final bool busy;

  /// The caller's error, shown under the field.
  final String? errorText;

  /// Cancel stays enabled while [busy].
  final bool cancelWhileBusy;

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
    if (code.isEmpty || _busy || widget.busy) return;
    final action = widget.onSubmit;
    if (action == null) {
      Navigator.of(context).pop(code);
      return;
    }
    await _run(() => action(code));
  }

  Future<void> _cancel() async {
    final skip = widget.onSkip;
    if (skip == null) {
      Navigator.of(context).pop();
      return;
    }
    await _run(skip);
  }

  /// Runs [action] once with both buttons disabled. An error stays under the
  /// field; the dialog is usable again either way.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e.toString().replaceFirst(
            RegExp(r'^\w*Exception:\s*'),
            '',
          ),
        );
      }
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
    final busy = _busy || widget.busy;
    final canSubmit = _code.text.trim().isNotEmpty && !busy;
    final canCancel = !_busy && (!widget.busy || widget.cancelWhileBusy);
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        backgroundColor: PosTokens.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          // Scrolls when the keyboard leaves a short landscape screen too
          // little height, so Cancel and Submit stay reachable.
          child: SingleChildScrollView(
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
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  onChanged: (value) {
                    setState(() => _error = null);
                    widget.onChanged?.call(value);
                  },
                  onSubmitted: (_) => _submit(),
                  style: PosTokens.body.copyWith(fontSize: 15),
                  decoration: InputDecoration(
                    hintText: l10n.refundEnterPurchaseCodeHint,
                    hintStyle: PosTokens.body.copyWith(
                      fontSize: 15,
                      color: PosTokens.ink4,
                    ),
                    errorText: _error ?? widget.errorText,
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
                        onPressed: canCancel ? _cancel : null,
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
                        child: busy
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
      ),
    );
  }
}

/// The POS cart's purchase-code dialog for a sale to a buyer with a TIN. Only
/// the look: it needs the sale's [PurchaseCodeFormBloc] above it, and the
/// cart's `FormBlocListener` still does the work, as before.
///
/// Typing goes to the bloc's field and Submit calls the bloc's `submit()`.
/// The bloc's state drives the spinner and the error under the field. Cancel
/// calls [onCancel] at any time, also while the sale is signing.
class SalePurchaseCodeDialog extends StatelessWidget {
  const SalePurchaseCodeDialog({super.key, required this.onCancel});

  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final bloc = context.read<PurchaseCodeFormBloc>();
    return BlocBuilder<PurchaseCodeFormBloc, FormBlocState<String, String>>(
      builder: (context, state) =>
          BlocBuilder<TextFieldBloc, TextFieldBlocState>(
            bloc: bloc.purchaseCode,
            builder: (context, field) {
              final failed =
                  state is FormBlocFailure || state is FormBlocSubmissionFailed;
              return PurchaseCodeDialog(
                busy: state is FormBlocSubmitting,
                cancelWhileBusy: true,
                errorText: failed ? field.error?.toString() : null,
                onChanged: bloc.purchaseCode.changeValue,
                onSubmit: (_) async => bloc.submit(),
                onSkip: () async => onCancel(),
              );
            },
          ),
    );
  }
}
