import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_typeahead/flutter_typeahead.dart';

import '../../../theme/pos_tokens.dart';

/// Production's item search: type to look items up, tap one to pick it.
///
/// [controller] must be one stable instance for the picker's life:
/// RawTypeAheadField disposes the controller it made itself the moment
/// `controller` goes from null to non-null.
class ProductionVariantPicker extends StatelessWidget {
  const ProductionVariantPicker({
    super.key,
    required this.controller,
    required this.search,
    required this.onSelected,
    required this.builder,
    required this.emptyTitle,
    required this.emptyHint,
  });

  final TextEditingController controller;
  final Future<List<Variant>> Function(String search) search;
  final ValueChanged<Variant> onSelected;
  final Widget Function(BuildContext, TextEditingController, FocusNode) builder;
  final String emptyTitle;
  final String emptyHint;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return TypeAheadField<Variant>(
      constraints: const BoxConstraints(maxHeight: 260),
      suggestionsCallback: search,
      controller: controller,
      onSelected: onSelected,
      builder: builder,
      itemBuilder: (context, variant) => ListTile(
        dense: true,
        leading: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: PosTokens.surface2,
            borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          ),
          child: const Icon(
            Icons.inventory_2_outlined,
            color: PosTokens.ink2,
            size: 18,
          ),
        ),
        title: Text(variant.name, style: PosTokens.bodyStrong),
        subtitle: Text(
          l10n.skuLabel(variant.sku ?? l10n.productionOutputNotAvailable),
          style: PosTokens.meta,
        ),
      ),
      emptyBuilder: (context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.search_off, size: 28, color: PosTokens.ink4),
            const SizedBox(height: 8),
            Text(emptyTitle, style: PosTokens.bodyStrong),
            const SizedBox(height: 4),
            Text(emptyHint, textAlign: TextAlign.center, style: PosTokens.meta),
          ],
        ),
      ),
    );
  }
}
