import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_sheets.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Asks the receiving branch how much of each in-transit line arrived.
///
/// Pops with `{itemId: arrived}` (each 0..sent), or null when cancelled.
/// Every field starts at the full quantity sent; whatever is entered below it
/// is shown live as lost in transit.
class ReceiveTransferDialog extends StatefulWidget {
  const ReceiveTransferDialog({super.key, required this.request});

  final InventoryRequest request;

  static Future<Map<String, int>?> show(
    BuildContext context,
    InventoryRequest request,
  ) => showHandoverPanel<Map<String, int>>(
    context,
    dialogWidth: HandoverSheetFrame.maxWidth,
    builder: (dialog) => HandoverSheetFrame(
      dialog: dialog,
      title: context.flipperL10n.transferReceiveTitle,
      subtitle: context.flipperL10n.transferReceiveHint,
      child: ReceiveTransferDialog(request: request),
    ),
  );

  @override
  State<ReceiveTransferDialog> createState() => _ReceiveTransferDialogState();
}

class _ReceiveTransferDialogState extends State<ReceiveTransferDialog> {
  late final List<({TransactionItem item, int sent})> _lines;
  late final Map<String, int> _arrived;

  @override
  void initState() {
    super.initState();
    _lines = [
      for (final item
          in widget.request.transactionItems ?? const <TransactionItem>[])
        if (transferOutstanding(widget.request, item) > 0)
          (item: item, sent: transferOutstanding(widget.request, item)),
    ];
    _arrived = {for (final l in _lines) l.item.id: l.sent};
  }

  void _setArrived(String itemId, int sent, String raw) {
    final value = int.tryParse(raw);
    setState(() {
      _arrived[itemId] = value == null
          ? 0
          : (value < 0 ? 0 : (value > sent ? sent : value));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    Widget heading(String text) => Text(
      text.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: PosTokens.eyebrow,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: _ReceiveRow(
            name: const SizedBox.shrink(),
            sent: heading(l10n.transferColSent),
            arrived: heading(l10n.transferReceiveArrived),
            lost: heading(l10n.transferColLost),
          ),
        ),
        const Divider(height: 1, color: PosTokens.line),
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            itemCount: _lines.length,
            separatorBuilder: (_, _) =>
                const Divider(height: 1, color: PosTokens.line),
            itemBuilder: (context, i) => _line(_lines[i]),
          ),
        ),
        HandoverFooter(
          children: [
            HandoverPrimaryButton(
              key: const ValueKey('confirm-receipt'),
              label: l10n.transferReceiveConfirm,
              onPressed: _lines.isEmpty
                  ? null
                  : () => Navigator.of(context).pop(Map.of(_arrived)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _line(({TransactionItem item, int sent}) line) {
    final id = line.item.id;
    final lost = line.sent - (_arrived[id] ?? 0);
    final number = PosTokens.bodyStrong.copyWith(
      fontSize: 14,
      fontFeatures: kTabular,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: _ReceiveRow(
        name: Text(
          line.item.name,
          style: PosTokens.bodyStrong.copyWith(fontSize: 14),
        ),
        sent: Text('${line.sent}', textAlign: TextAlign.right, style: number),
        arrived: TextFormField(
          key: ValueKey('arrived-$id'),
          initialValue: '${line.sent}',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textAlign: TextAlign.right,
          style: number,
          decoration: transferFieldDecoration(),
          onChanged: (v) => _setArrived(id, line.sent, v),
        ),
        lost: Text(
          '$lost',
          key: ValueKey('lost-$id'),
          textAlign: TextAlign.right,
          style: number.copyWith(
            color: lost > 0 ? PosTokens.warnAmber : PosTokens.ink4,
          ),
        ),
      ),
    );
  }
}

/// One row of the Sent / Arrived / Lost table; the header uses it too, so the
/// columns always line up.
class _ReceiveRow extends StatelessWidget {
  const _ReceiveRow({
    required this.name,
    required this.sent,
    required this.arrived,
    required this.lost,
  });

  final Widget name;
  final Widget sent;
  final Widget arrived;
  final Widget lost;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: name),
        for (final cell in [sent, arrived, lost]) ...[
          const SizedBox(width: 10),
          SizedBox(width: 82, child: cell),
        ],
      ],
    );
  }
}
