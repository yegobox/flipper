/// One raw material a work order uses: how much of it goes into **one** unit
/// of the product, so recording half the plan uses half the material.
class WorkOrderMaterial {
  const WorkOrderMaterial({
    required this.variantId,
    required this.name,
    required this.qtyPerUnit,
    this.unit,
  });

  final String variantId;

  /// Denormalized for display, like `WorkOrder.variantName`.
  final String name;
  final double qtyPerUnit;
  final String? unit;

  Map<String, dynamic> toJson() => {
        'variantId': variantId,
        'name': name,
        'qtyPerUnit': qtyPerUnit,
        'unit': unit,
      };

  /// The materials in [raw] (a Ditto array of maps). Entries without a
  /// variant or a quantity above zero say nothing usable and are dropped.
  static List<WorkOrderMaterial> listFrom(dynamic raw) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map &&
            entry['variantId'] is String &&
            (entry['variantId'] as String).isNotEmpty &&
            entry['qtyPerUnit'] is num &&
            (entry['qtyPerUnit'] as num) > 0)
          WorkOrderMaterial(
            variantId: entry['variantId'] as String,
            name: entry['name']?.toString() ?? '',
            qtyPerUnit: (entry['qtyPerUnit'] as num).toDouble(),
            unit: entry['unit']?.toString(),
          ),
    ];
  }
}
