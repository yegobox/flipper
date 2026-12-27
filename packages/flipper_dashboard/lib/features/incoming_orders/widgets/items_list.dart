// ignore_for_file: unused_result

import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/SnackBarMixin.dart';
import 'package:flipper_dashboard/features/incoming_orders/providers/incoming_orders_provider.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_sheets.dart'
    show transferFieldDecoration;
import 'package:flipper_dashboard/stockApprovalMixin.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/orders_provider.dart';
import 'package:flipper_models/providers/selection_provider.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class ItemsList extends HookConsumerWidget
    with StockRequestApprovalLogic, SnackBarMixin {
  final InventoryRequest request;
  final bool isIncoming;

  const ItemsList({Key? key, required this.request, this.isIncoming = true})
    : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final itemsAsync =
        request.transactionItems != null && request.transactionItems!.isNotEmpty
        ? AsyncValue.data(request.transactionItems!)
        : ref.watch(transactionItemsProvider(request.id));
    final l10n = context.flipperL10n;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.incomingOrdersItemsHeading, style: PosTokens.eyebrow),
        const SizedBox(height: 10),
        itemsAsync.when(
          data: (items) {
            if (items.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  l10n.incomingOrdersNoItems,
                  style: PosTokens.body.copyWith(color: PosTokens.ink3),
                ),
              );
            }
            final sorted = [...items]
              ..sort((a, b) => (a.name).compareTo(b.name));
            return Column(
              children: [
                for (var i = 0; i < sorted.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  _ItemRow(
                    item: sorted[i],
                    request: request,
                    isIncoming: isIncoming,
                    onUpdate: (item, qty) =>
                        _handleUpdate(context, ref, item, qty),
                  ),
                ],
              ],
            );
          },
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
          error: (error, _) => Text(
            l10n.incomingOrdersErrorLoadingItems('$error'),
            style: PosTokens.body.copyWith(color: PosTokens.lossInk),
          ),
        ),
      ],
    );
  }

  void _handleUpdate(
    BuildContext context,
    WidgetRef ref,
    TransactionItem item,
    double quantity,
  ) {
    try {
      updateRequestedQuantity(
        request: request,
        item: item,
        newQuantity: quantity.toInt(),
        context: context,
      );

      final stringValue = ref.read(stringProvider);
      final search = stringValue?.isNotEmpty == true ? stringValue : null;
      ref.refresh(
        stockRequestsProvider(status: RequestStatus.pending, search: search),
      );
      ref.refresh(
        outgoingStockRequestsProvider(
          status: RequestStatus.pending,
          search: search,
        ),
      );
    } catch (e) {
      showCustomSnackBar(
        context,
        context.flipperL10n.incomingOrdersUpdateItemFailed(e.toString()),
        type: NotificationType.error,
      );
    }
  }
}

class _ItemRow extends HookConsumerWidget {
  final TransactionItem item;
  final InventoryRequest request;
  final bool isIncoming;
  final void Function(TransactionItem, double) onUpdate;

  const _ItemRow({
    required this.item,
    required this.request,
    required this.isIncoming,
    required this.onUpdate,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isBulkMode = ref.watch(selectionProvider.select((s) => s.isNotEmpty));
    final isEditing = useState(false);
    final canEditOutgoing =
        !isIncoming && request.status == RequestStatus.pending && !isBulkMode;
    final quantityController = useTextEditingController(
      text: '${item.quantityRequested ?? 0}',
    );

    useEffect(() {
      if (!isEditing.value) {
        quantityController.text = '${item.quantityRequested ?? 0}';
      }
      return null;
    }, [isEditing.value, item.quantityRequested]);

    // Pending requests (incoming or outgoing) show the requested qty; only
    // approved/partial requests show the approved-vs-requested split.
    final isPending = request.status == RequestStatus.pending;
    final l10n = context.flipperL10n;

    final editing = isEditing.value && canEditOutgoing;

    void save() {
      onUpdate(item, double.tryParse(quantityController.text) ?? 0);
      isEditing.value = false;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: PosTokens.surface2,
        borderRadius: BorderRadius.circular(PosTokens.radiusMd),
        border: Border.all(color: PosTokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  item.name,
                  style: PosTokens.bodyStrong.copyWith(fontSize: 14),
                ),
              ),
              if (!editing) ...[
                const SizedBox(width: 12),
                _quantity(l10n, isPending: isPending),
              ],
              if (canEditOutgoing) ...[
                const SizedBox(width: 8),
                IconButton(
                  key: ValueKey('edit-${item.id}'),
                  tooltip: editing ? l10n.cancel : l10n.edit,
                  onPressed: () => isEditing.value = !isEditing.value,
                  iconSize: 17,
                  style: IconButton.styleFrom(
                    backgroundColor: PosTokens.surface,
                    foregroundColor: PosTokens.blue,
                    fixedSize: const Size.square(36),
                    minimumSize: const Size.square(36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    side: const BorderSide(color: PosTokens.line),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                    ),
                  ),
                  icon: Icon(editing ? Icons.close : Icons.edit_outlined),
                ),
              ],
            ],
          ),
          if (editing) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.incomingOrdersUpdateQtyLabel,
                    style: PosTokens.body.copyWith(color: PosTokens.ink3),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 80,
                  child: TextFormField(
                    controller: quantityController,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.right,
                    onFieldSubmitted: (_) => save(),
                    style: PosTokens.bodyStrong,
                    decoration: transferFieldDecoration(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: save,
                  style: FilledButton.styleFrom(
                    backgroundColor: PosTokens.blue,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                    ),
                  ),
                  child: Text(l10n.incomingOrdersUpdate),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// "Requested: 10", or "Approved: 5/10" once sent, on the right edge so the
  /// numbers of every row line up.
  Widget _quantity(FlipperAppLocalizations l10n, {required bool isPending}) {
    final requested = item.quantityRequested ?? 0;
    return Text.rich(
      TextSpan(
        style: PosTokens.body.copyWith(color: PosTokens.ink3),
        children: [
          TextSpan(
            text: isPending
                ? '${l10n.incomingOrdersRequestedLabel} '
                : '${l10n.incomingOrdersApprovedLabel} ',
          ),
          TextSpan(
            text: isPending
                ? '$requested'
                : '${item.quantityApproved ?? 0}/$requested',
            style: PosTokens.bodyStrong.copyWith(
              color: isPending ? PosTokens.ink1 : PosTokens.gainInk,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      textAlign: TextAlign.right,
    );
  }
}
