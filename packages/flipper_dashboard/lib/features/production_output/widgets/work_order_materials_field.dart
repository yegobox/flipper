import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/material.dart';

import '../../../manual_purchase/amount_input.dart';
import '../../../theme/pos_tokens.dart';
import 'production_dialogs.dart';
import 'production_variant_picker.dart';

/// A raw material being edited in the work order form. The box shows the
/// total for the whole order; what is saved is the amount per unit made.
class MaterialDraft {
  MaterialDraft({required this.variant, this.perUnit, this.fromRecipe = false});

  final Variant variant;

  /// Filled in from the product's recipe, so it goes when the product does.
  final bool fromRecipe;

  /// Known from the recipe, or once a total was typed against a plan. Null
  /// while only a total is known.
  double? perUnit;

  /// Null until read, or when the item has no stock record.
  double? onHand;

  final TextEditingController total = TextEditingController();

  double? get totalQuantity {
    final quantity = parseAmount(total.text);
    return quantity > 0 ? quantity : null;
  }

  bool get isShort {
    final needed = totalQuantity;
    final held = onHand;
    return needed != null && held != null && needed > held;
  }

  /// The plan changed to [planned]: keep the amount per unit, move the total.
  void rescale(double? planned) {
    final each = perUnit;
    if (each == null || planned == null || planned <= 0) return;
    total.text = formatAmountForEdit(each * planned);
  }

  /// The total was typed, so it decides the amount per unit from now on.
  void totalEdited(double? planned) {
    perUnit = null;
    settle(planned);
  }

  /// Works [perUnit] out from the total, once both numbers are there.
  void settle(double? planned) {
    final quantity = totalQuantity;
    if (perUnit != null || quantity == null) return;
    if (planned == null || planned <= 0) return;
    perUnit = quantity / planned;
  }

  void dispose() => total.dispose();
}

/// The raw materials of a work order: a search box that adds, and one row per
/// material with its quantity, stock on hand and a remove button.
class WorkOrderMaterialsField extends StatelessWidget {
  const WorkOrderMaterialsField({
    super.key,
    required this.materials,
    required this.searchController,
    required this.search,
    required this.onAdd,
    required this.onRemove,
    required this.onTotalChanged,
    this.isLoadingRecipe = false,
  });

  final List<MaterialDraft> materials;
  final TextEditingController searchController;
  final Future<List<Variant>> Function(String search) search;
  final ValueChanged<Variant> onAdd;
  final ValueChanged<MaterialDraft> onRemove;
  final ValueChanged<MaterialDraft> onTotalChanged;
  final bool isLoadingRecipe;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return FormField<void>(
      validator: (_) =>
          materials.isEmpty ? l10n.productionOutputMaterialRequired : null,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.productionOutputMaterials, style: PosTokens.sectionTitle),
          const SizedBox(height: 2),
          Text(
            materials.any((m) => m.fromRecipe)
                ? l10n.productionOutputMaterialsFromRecipe
                : l10n.productionOutputMaterialsHint,
            style: PosTokens.meta,
          ),
          const SizedBox(height: 10),
          if (isLoadingRecipe)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: LinearProgressIndicator(
                minHeight: 2,
                color: PosTokens.blue,
                backgroundColor: PosTokens.line,
              ),
            ),
          if (materials.isNotEmpty) ...[
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: PosTokens.line),
                borderRadius: BorderRadius.circular(PosTokens.radiusLg),
              ),
              child: Column(
                children: [
                  for (final (i, material) in materials.indexed) ...[
                    if (i > 0) const Divider(height: 1, color: PosTokens.line),
                    _MaterialRow(
                      key: ValueKey('material-${material.variant.id}'),
                      material: material,
                      onRemove: () => onRemove(material),
                      onChanged: () => onTotalChanged(material),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          ProductionVariantPicker(
            controller: searchController,
            search: search,
            onSelected: (variant) {
              onAdd(variant);
              field.reset();
            },
            emptyTitle: l10n.productionOutputNoMaterialsFound,
            emptyHint: l10n.productionOutputNoMaterialsHint,
            builder: (context, controller, focusNode) => TextField(
              key: const ValueKey('work-order-add-material'),
              controller: controller,
              focusNode: focusNode,
              style: PosTokens.body.copyWith(fontSize: 14),
              decoration: productionInputDecoration(
                hint: l10n.productionOutputAddMaterial,
                prefixIcon: Icons.add,
              ).copyWith(errorText: field.errorText),
            ),
          ),
        ],
      ),
    );
  }
}

class _MaterialRow extends StatelessWidget {
  const _MaterialRow({
    super.key,
    required this.material,
    required this.onRemove,
    required this.onChanged,
  });

  final MaterialDraft material;
  final VoidCallback onRemove;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final onHand = material.onHand;
    final unit = material.variant.unit?.trim() ?? '';
    final held = onHand == null
        ? ''
        : '${formatAmountForEdit(onHand)} $unit'.trim();
    final short = material.isShort;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    material.variant.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PosTokens.bodyStrong,
                  ),
                  if (onHand != null) ...[
                    const SizedBox(height: 2),
                    // A note only: stock is often counted late, so running
                    // short never stops the order.
                    Text(
                      short
                          ? l10n.productionOutputMaterialLowStock(held)
                          : l10n.productionOutputMaterialInStock(held),
                      style: PosTokens.meta.copyWith(
                        color: short ? PosTokens.warnAmber : null,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 112,
            child: TextFormField(
              key: ValueKey('material-qty-${material.variant.id}'),
              controller: material.total,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textAlign: TextAlign.end,
              style: PosTokens.body.copyWith(fontSize: 14),
              decoration: productionInputDecoration(
                label: l10n.productionOutputMaterialQuantity,
              ).copyWith(errorMaxLines: 2),
              onChanged: (_) => onChanged(),
              validator: (value) {
                if ((value ?? '').trim().isEmpty) {
                  return l10n.productionOutputRequired;
                }
                return material.totalQuantity == null
                    ? l10n.invalidQuantity
                    : null;
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            color: PosTokens.ink3,
            tooltip: l10n.productionOutputMaterialRemove(material.variant.name),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
