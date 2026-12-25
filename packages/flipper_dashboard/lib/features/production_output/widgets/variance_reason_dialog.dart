import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';

import '../../../theme/pos_tokens.dart';
import '../models/production_output_models.dart';
import 'production_dialogs.dart';

/// Why the output is off plan, and what the user added about it.
typedef VarianceReasonResult = ({String reason, String? notes});

/// Asks why the recorded output is far off plan. Pops a
/// [VarianceReasonResult], or null when the user goes back.
class VarianceReasonDialog extends StatefulWidget {
  const VarianceReasonDialog({super.key});

  static Future<VarianceReasonResult?> show(BuildContext context) =>
      showDialog<VarianceReasonResult>(
        context: context,
        builder: (_) => const VarianceReasonDialog(),
      );

  @override
  State<VarianceReasonDialog> createState() => _VarianceReasonDialogState();
}

class _VarianceReasonDialogState extends State<VarianceReasonDialog> {
  VarianceReasonCategory? _selected;
  final _notesController = TextEditingController();

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  void _confirm() {
    final notes = _notesController.text.trim();
    Navigator.of(context).pop<VarianceReasonResult>((
      reason: _selected!.name,
      notes: notes.isEmpty ? null : notes,
    ));
  }

  Widget _tile(VarianceReasonCategory reason) => _ReasonTile(
    key: ValueKey('variance-reason-${reason.name}'),
    reason: reason,
    isSelected: _selected == reason,
    onTap: () => setState(() => _selected = reason),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    const reasons = VarianceReasonCategory.values;
    return ProductionDialogShell(
      title: l10n.productionOutputVarianceReason,
      icon: Icons.warning_amber_rounded,
      tone: PosTokens.warnAmber,
      maxWidth: 520,
      actions: [
        TextButton(
          style: productionGhostButtonStyle(),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        ElevatedButton(
          style: productionPrimaryButtonStyle(),
          onPressed: _selected == null ? null : _confirm,
          child: Text(l10n.confirm),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.productionOutputVarianceReasonHint),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 400 ? 2 : 1;
              return Column(
                children: [
                  for (var i = 0; i < reasons.length; i += columns) ...[
                    if (i > 0) const SizedBox(height: 8),
                    if (columns == 1)
                      _tile(reasons[i])
                    else
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: _tile(reasons[i])),
                            const SizedBox(width: 8),
                            Expanded(
                              child: i + 1 < reasons.length
                                  ? _tile(reasons[i + 1])
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('variance-notes'),
            controller: _notesController,
            minLines: 2,
            maxLines: 4,
            style: PosTokens.body.copyWith(fontSize: 14),
            decoration: productionInputDecoration(
              label: l10n.productionOutputAdditionalNotes,
              hint: l10n.productionOutputVarianceNotesHint,
            ),
          ),
        ],
      ),
    );
  }
}

class _ReasonTile extends StatelessWidget {
  const _ReasonTile({
    super.key,
    required this.reason,
    required this.isSelected,
    required this.onTap,
  });

  final VarianceReasonCategory reason;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Semantics(
      selected: isSelected,
      button: true,
      child: Material(
        color: isSelected ? PosTokens.blueTint : PosTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          side: BorderSide(
            color: isSelected ? PosTokens.blue : PosTokens.lineStrong,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  _icon(reason),
                  size: 18,
                  color: isSelected ? PosTokens.blue : PosTokens.ink3,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        reason.localizedLabel(l10n),
                        style: PosTokens.bodyStrong,
                      ),
                      Text(
                        reason.localizedDescription(l10n),
                        style: PosTokens.meta,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static IconData _icon(VarianceReasonCategory reason) => switch (reason) {
    VarianceReasonCategory.machine => Icons.precision_manufacturing_outlined,
    VarianceReasonCategory.material => Icons.inventory_2_outlined,
    VarianceReasonCategory.labor => Icons.people_outline,
    VarianceReasonCategory.quality => Icons.verified_outlined,
    VarianceReasonCategory.planning => Icons.event_note_outlined,
    VarianceReasonCategory.other => Icons.help_outline,
  };
}
