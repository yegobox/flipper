import 'dart:math' as math;

import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_animated_sheet.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Sheet chrome for the transfer screens: grab handle, title, close button.
/// With [dialog] it is a centred card instead (desktop).
class HandoverSheetFrame extends StatelessWidget {
  const HandoverSheetFrame({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.dialog = false,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final bool dialog;

  /// Widest the frame gets, on any screen.
  static const double maxWidth = 520;

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.88;
    return Material(
      color: PosTokens.surface,
      borderRadius: dialog
          ? BorderRadius.circular(MposTokens.radiusLg)
          : const BorderRadius.vertical(
              top: Radius.circular(MposTokens.sheetRadius),
            ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH, maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dialog)
              const SizedBox(height: 12)
            else ...[
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: PosTokens.lineStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 12, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: PosTokens.ink1,
                            letterSpacing: -0.2,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: const TextStyle(
                              fontSize: 13.5,
                              color: PosTokens.ink3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    style: IconButton.styleFrom(
                      backgroundColor: PosTokens.surface2,
                    ),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

/// Shows [frame] as a bottom sheet on phones, a centred dialog otherwise.
Future<T?> showHandoverPanel<T>(
  BuildContext context, {
  required Widget Function(bool dialog) builder,
  double dialogWidth = 460,
}) {
  final phone = MediaQuery.sizeOf(context).width < 600;
  if (phone) {
    return showMposAnimatedSheet<T>(
      context: context,
      builder: (_) => builder(false),
    );
  }
  return showDialog<T>(
    context: context,
    builder: (_) => Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: SizedBox(width: dialogWidth, child: builder(true)),
      ),
    ),
  );
}

/// Small bordered field used in the transfer dialogs and item rows.
InputDecoration transferFieldDecoration() {
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(PosTokens.radiusMd),
        borderSide: BorderSide(color: color, width: width),
      );
  return InputDecoration(
    isDense: true,
    filled: true,
    fillColor: PosTokens.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
    border: border(PosTokens.lineStrong),
    enabledBorder: border(PosTokens.lineStrong),
    focusedBorder: border(PosTokens.blue, 2),
  );
}

// ---------------------------------------------------------------------------
// Type the driver's code
// ---------------------------------------------------------------------------

/// Six boxes for the driver's code. [check] returns null when the code is
/// accepted (the sheet then closes with true), else the message to show.
///
/// With [onSkip], a manager ([canOverrideHandoverProvider]) also gets "Driver
/// can't hand over": it runs [onSkip], and true closes the sheet with true.
/// Everyone else is told to ask a manager.
Future<bool?> showHandoverCodeSheet(
  BuildContext context, {
  required String driverName,
  required String? Function(String code) check,
  Future<bool> Function()? onSkip,
}) {
  final l10n = context.flipperL10n;
  return showHandoverPanel<bool>(
    context,
    builder: (dialog) => HandoverSheetFrame(
      dialog: dialog,
      title: l10n.handoverTypeCodeTitle,
      subtitle: driverName.isEmpty
          ? null
          : l10n.handoverTypeCodeHint(driverName),
      child: _CodeEntry(check: check, onSkip: onSkip),
    ),
  );
}

class _CodeEntry extends StatefulWidget {
  const _CodeEntry({required this.check, this.onSkip});

  final String? Function(String code) check;
  final Future<bool> Function()? onSkip;

  @override
  State<_CodeEntry> createState() => _CodeEntryState();
}

class _CodeEntryState extends State<_CodeEntry>
    with SingleTickerProviderStateMixin {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _shake.dispose();
    super.dispose();
  }

  void _changed(String value) {
    setState(() => _error = null);
    if (value.length < 6) return;
    final error = widget.check(value);
    if (error == null) {
      Navigator.of(context).pop(true);
      return;
    }
    HapticFeedback.vibrate();
    _shake.forward(from: 0);
    setState(() => _error = error);
    _controller.clear();
  }

  /// True while [_CodeEntry.onSkip] runs, so a double tap never opens the
  /// reason twice.
  bool _skipping = false;

  Future<void> _skip() async {
    if (_skipping) return;
    setState(() => _skipping = true);
    var skipped = false;
    try {
      skipped = await widget.onSkip!();
    } finally {
      if (mounted) setState(() => _skipping = false);
    }
    if (!mounted) return;
    if (skipped) {
      Navigator.of(context).pop(true);
    } else {
      _focus.requestFocus();
    }
  }

  /// Watched here, not read by the caller: a user's access loads from a
  /// stream, so a single read could say "not a manager" too early.
  Widget _skipRow(FlipperAppLocalizations l10n) => Consumer(
    builder: (context, ref, _) => ref.watch(canOverrideHandoverProvider)
        ? TextButton(
            key: const ValueKey('handover-skip'),
            onPressed: _skipping ? null : _skip,
            style: TextButton.styleFrom(foregroundColor: PosTokens.blue),
            child: Text(l10n.handoverDriverCannot),
          )
        : Text(
            l10n.handoverAskManager,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13.5, color: PosTokens.ink3),
          ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final digits = _controller.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The real input is invisible; the boxes draw it.
          SizedBox(
            height: 0,
            child: Opacity(
              opacity: 0,
              child: TextField(
                key: const ValueKey('handover-code-input'),
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: _changed,
              ),
            ),
          ),
          GestureDetector(
            onTap: _focus.requestFocus,
            child: AnimatedBuilder(
              animation: _shake,
              builder: (context, child) {
                final t = _shake.value;
                return Transform.translate(
                  offset: Offset(math.sin(t * math.pi * 6) * 10 * (1 - t), 0),
                  child: child,
                );
              },
              // 310 px of boxes and gaps: shrink to fit a narrow phone
              // (320 px less the sheet's padding) rather than overflow.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < 6; i++) ...[
                      if (i == 3) const SizedBox(width: 14),
                      if (i > 0 && i != 3) const SizedBox(width: 8),
                      _CodeBox(
                        digit: i < digits.length ? digits[i] : '',
                        active: i == digits.length,
                        error: _error != null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _error ?? l10n.handoverTypeCodeFooter,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: _error != null ? FontWeight.w700 : FontWeight.w400,
              color: _error != null ? MposTokens.lossInk : PosTokens.ink3,
            ),
          ),
          if (widget.onSkip != null) ...[
            const SizedBox(height: 12),
            _skipRow(l10n),
          ],
        ],
      ),
    );
  }
}

class _CodeBox extends StatelessWidget {
  const _CodeBox({
    required this.digit,
    required this.active,
    required this.error,
  });

  final String digit;
  final bool active;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final border = error
        ? MposTokens.loss
        : active
        ? PosTokens.blue
        : PosTokens.lineStrong;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 44,
      height: 56,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: PosTokens.surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: active || error ? 2 : 1.5),
      ),
      child: Text(
        digit,
        style: const TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w800,
          color: PosTokens.ink1,
          fontFeatures: kTabular,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Manager: skip the handover
// ---------------------------------------------------------------------------

/// Why the driver cannot hand over. Returns the reason, or null if cancelled.
Future<String?> showHandoverOverrideSheet(
  BuildContext context, {
  required String driverName,
}) {
  final l10n = context.flipperL10n;
  return showHandoverPanel<String>(
    context,
    builder: (dialog) => HandoverSheetFrame(
      dialog: dialog,
      title: l10n.handoverOverrideTitle,
      subtitle: l10n.handoverOverrideHint,
      child: const _OverrideForm(),
    ),
  );
}

class _OverrideForm extends StatefulWidget {
  const _OverrideForm();

  @override
  State<_OverrideForm> createState() => _OverrideFormState();
}

class _OverrideFormState extends State<_OverrideForm> {
  String? _reason;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final reasons = [
      l10n.handoverReasonPhoneDead,
      l10n.handoverReasonPhoneLost,
      l10n.handoverReasonNoApp,
      l10n.handoverReasonOther,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final r in reasons)
                ChoiceChip(
                  label: Text(r),
                  selected: _reason == r,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    setState(() => _reason = r);
                  },
                  showCheckmark: false,
                  labelStyle: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _reason == r ? PosTokens.blue : PosTokens.ink2,
                  ),
                  backgroundColor: PosTokens.surface2,
                  selectedColor: PosTokens.blueTint,
                  side: BorderSide(
                    color: _reason == r ? PosTokens.blue : PosTokens.line,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          HandoverPrimaryButton(
            label: l10n.handoverOverrideConfirm,
            onPressed: _reason == null
                ? null
                : () => Navigator.of(context).pop(_reason),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Type a count
// ---------------------------------------------------------------------------

/// Type how many of [name] arrived (0..[sent]). Null if cancelled.
Future<int?> showHandoverQuantitySheet(
  BuildContext context, {
  required String name,
  required int sent,
  required int initial,
}) {
  final l10n = context.flipperL10n;
  return showHandoverPanel<int>(
    context,
    builder: (dialog) => HandoverSheetFrame(
      dialog: dialog,
      title: name,
      subtitle: l10n.transferReceiveSent(sent),
      child: _QuantityEntry(sent: sent, initial: initial),
    ),
  );
}

class _QuantityEntry extends StatefulWidget {
  const _QuantityEntry({required this.sent, required this.initial});

  final int sent;
  final int initial;

  @override
  State<_QuantityEntry> createState() => _QuantityEntryState();
}

class _QuantityEntryState extends State<_QuantityEntry> {
  late final _controller = TextEditingController(text: '${widget.initial}');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  int? get _value {
    final v = int.tryParse(_controller.text);
    if (v == null || v < 0 || v > widget.sent) return null;
    return v;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            style: const TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w800,
              color: PosTokens.ink1,
              fontFeatures: kTabular,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: PosTokens.surface2,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(MposTokens.radiusMd),
                borderSide: const BorderSide(color: PosTokens.line),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(MposTokens.radiusMd),
                borderSide: const BorderSide(color: PosTokens.line, width: 1.5),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(MposTokens.radiusMd),
                borderSide: const BorderSide(color: PosTokens.blue, width: 2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          HandoverPrimaryButton(
            label: l10n.receiveSetCount,
            onPressed: _value == null
                ? null
                : () => Navigator.of(context).pop(_value),
          ),
        ],
      ),
    );
  }
}
