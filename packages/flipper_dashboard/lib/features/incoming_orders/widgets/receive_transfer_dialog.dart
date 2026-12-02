import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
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
  ) => showDialog<Map<String, int>>(
    context: context,
    builder: (_) => ReceiveTransferDialog(request: request),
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
    return AlertDialog(
      title: Text(
        l10n.transferReceiveTitle,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.transferReceiveHint,
              style: OmTokens.text(color: OmTokens.ink2, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _lines.length,
                separatorBuilder: (_, __) => const Divider(height: 20),
                itemBuilder: (context, i) {
                  final line = _lines[i];
                  final arrived = _arrived[line.item.id] ?? 0;
                  final lost = line.sent - arrived;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              line.item.name,
                              style: OmTokens.text(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l10n.transferReceiveSent(line.sent),
                              style: OmTokens.text(
                                color: OmTokens.ink2,
                                fontSize: 13,
                              ),
                            ),
                            if (lost > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  l10n.transferReceiveLost(lost),
                                  key: ValueKey('lost-${line.item.id}'),
                                  style: OmTokens.text(
                                    color: PosTokens.warnAmber,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 96,
                        child: TextFormField(
                          key: ValueKey('arrived-${line.item.id}'),
                          initialValue: '${line.sent}',
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: InputDecoration(
                            labelText: l10n.transferReceiveArrived,
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (v) =>
                              _setArrived(line.item.id, line.sent, v),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('confirm-receipt'),
          style: FilledButton.styleFrom(backgroundColor: PosTokens.blue),
          onPressed: _lines.isEmpty
              ? null
              : () => Navigator.of(context).pop(Map.of(_arrived)),
          child: Text(l10n.transferReceiveConfirm),
        ),
      ],
    );
  }
}
