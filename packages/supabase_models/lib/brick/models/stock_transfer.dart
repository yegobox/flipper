/// Receipt and RRA bookkeeping for a branch stock transfer
/// ([InventoryRequest]). Plain classes stored inside the `stock_requests`
/// Ditto document; not Brick models.
///
/// Each branch writes only its own fields so the two never overwrite each
/// other: the sender writes `transactionItems`, `receiptRequired` and
/// `rraOutLegs`; the receiver writes `receipts`, `receivedAt`/`receivedBy` and
/// `rraInLegs`.
library;

/// What the receiving branch confirmed for one request line.
class TransferLineReceipt {
  const TransferLineReceipt({
    this.received = 0,
    this.lost = 0,
    this.destVariantId,
  });

  /// Units the receiver confirmed arrived (added to its stock).
  final int received;

  /// Units sent but confirmed missing on arrival (lost in transit).
  final int lost;

  /// The receiver's own variant for this line, once found or created.
  final String? destVariantId;

  TransferLineReceipt copyWith({
    int? received,
    int? lost,
    String? destVariantId,
  }) => TransferLineReceipt(
    received: received ?? this.received,
    lost: lost ?? this.lost,
    destVariantId: destVariantId ?? this.destVariantId,
  );

  Map<String, dynamic> toMap() => {
    'received': received,
    'lost': lost,
    if (destVariantId != null) 'destVariantId': destVariantId,
  };

  static TransferLineReceipt fromMap(Map<dynamic, dynamic> map) =>
      TransferLineReceipt(
        received: (map['received'] as num?)?.toInt() ?? 0,
        lost: (map['lost'] as num?)?.toInt() ?? 0,
        destVariantId: map['destVariantId']?.toString(),
      );

  /// Parses the `receipts` field ({itemId: {...}}); bad entries are skipped.
  static Map<String, TransferLineReceipt> parseAll(dynamic raw) {
    if (raw is! Map) return const {};
    final out = <String, TransferLineReceipt>{};
    raw.forEach((key, value) {
      if (value is Map) out[key.toString()] = fromMap(value);
    });
    return out;
  }
}

/// One line of an RRA stock movement for a transfer.
class TransferRraLegLine {
  const TransferRraLegLine({
    required this.itemId,
    required this.variantId,
    required this.qty,
    required this.name,
  });

  final String itemId;

  /// The variant at the branch that posts this leg (sender for `out`,
  /// receiver for `in`).
  final String variantId;
  final int qty;
  final String name;

  Map<String, dynamic> toMap() => {
    'itemId': itemId,
    'variantId': variantId,
    'qty': qty,
    'name': name,
  };

  static TransferRraLegLine fromMap(Map<dynamic, dynamic> map) =>
      TransferRraLegLine(
        itemId: map['itemId']?.toString() ?? '',
        variantId: map['variantId']?.toString() ?? '',
        qty: (map['qty'] as num?)?.toInt() ?? 0,
        name: map['name']?.toString() ?? '',
      );
}

/// One RRA stock movement for a transfer: `13` out at the sender or `04` in at
/// the receiver. The SAR number is reserved and stored before posting, so a
/// retry re-sends the same number instead of burning a new one.
class TransferRraLeg {
  const TransferRraLeg({
    required this.id,
    required this.kind,
    required this.branchId,
    required this.sarNo,
    required this.lines,
    this.orgSarNo,
    this.status = pending,
    this.error,
    this.attemptedAt,
  });

  static const String outKind = 'out';
  static const String inKind = 'in';

  static const String pending = 'pending';
  static const String synced = 'synced';
  static const String failed = 'failed';

  final String id;

  /// [outKind] or [inKind].
  final String kind;

  /// The branch that posts this leg.
  final String branchId;
  final int sarNo;

  /// For an `in` leg: the `out` leg's SAR number it receives.
  final int? orgSarNo;
  final List<TransferRraLegLine> lines;
  final String status;

  /// Short, customer-safe reason for the last failure.
  final String? error;
  final DateTime? attemptedAt;

  bool get isSynced => status == synced;

  TransferRraLeg copyWith({
    String? status,
    String? error,
    DateTime? attemptedAt,
  }) => TransferRraLeg(
    id: id,
    kind: kind,
    branchId: branchId,
    sarNo: sarNo,
    orgSarNo: orgSarNo,
    lines: lines,
    status: status ?? this.status,
    error: error,
    attemptedAt: attemptedAt ?? this.attemptedAt,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'kind': kind,
    'branchId': branchId,
    'sarNo': sarNo,
    if (orgSarNo != null) 'orgSarNo': orgSarNo,
    'lines': [for (final l in lines) l.toMap()],
    'status': status,
    if (error != null) 'error': error,
    if (attemptedAt != null) 'attemptedAt': attemptedAt!.toIso8601String(),
  };

  static TransferRraLeg fromMap(Map<dynamic, dynamic> map) => TransferRraLeg(
    id: map['id']?.toString() ?? '',
    kind: map['kind']?.toString() ?? outKind,
    branchId: map['branchId']?.toString() ?? '',
    sarNo: (map['sarNo'] as num?)?.toInt() ?? 0,
    orgSarNo: (map['orgSarNo'] as num?)?.toInt(),
    lines: [
      if (map['lines'] is List)
        for (final l in map['lines'] as List)
          if (l is Map) TransferRraLegLine.fromMap(l),
    ],
    status: map['status']?.toString() ?? pending,
    error: map['error']?.toString(),
    attemptedAt: map['attemptedAt'] == null
        ? null
        : DateTime.tryParse(map['attemptedAt'].toString()),
  );

  /// Parses an `rraOutLegs` / `rraInLegs` field; bad entries are skipped.
  static List<TransferRraLeg> parseAll(dynamic raw) => [
    if (raw is List)
      for (final l in raw)
        if (l is Map) fromMap(l),
  ];
}
