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
  }) =>
      TransferLineReceipt(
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

/// One receive of one request line, by one device: the receiver-owned record
/// behind [TransferLineReceipt].
///
/// Each claim is its own top-level field (`rc_<id>`) on the `stock_requests`
/// document, so two devices receiving at once merge instead of overwriting
/// each other. Only the device that wrote a claim ever changes it: it credits
/// the stock (then sets [credited]) and, when another device's earlier claim
/// already covered the same units, takes its own back (sets [voided]).
class TransferReceiptClaim {
  const TransferReceiptClaim({
    required this.id,
    required this.lineId,
    required this.received,
    required this.lost,
    required this.device,
    required this.batch,
    required this.at,
    this.credited = false,
    this.voided = false,
    this.destVariantId,
    this.stockId,
    this.linked = false,
    this.rraSettled = true,
  });

  /// Document field prefix; the rest is [id].
  static const String fieldPrefix = 'rc_';

  /// 32 hex characters (a UUID without dashes), safe as a DQL field name.
  final String id;
  final String lineId;
  final int received;
  final int lost;

  /// The device that wrote it, and the only one that may change it.
  final String device;

  /// Claims written by one Receive share a batch; its RRA `04` leg is
  /// `in_<batch>`.
  final String batch;
  final DateTime at;

  /// This device added [received] to the receiving branch's stock. Saved the
  /// moment the stock changed, before anything else, so a crash can never
  /// make the sweep add it twice.
  final bool credited;

  /// The stock document the units went into.
  final String? stockId;

  /// The receiving variant points at [stockId] (a separate step after the
  /// credit, finished by the sweep if it did not happen).
  final bool linked;

  /// For a taken-back claim: RRA no longer counts its units (its `04` was
  /// trimmed before posting, or a `16` went out). False while that is still
  /// to do.
  final bool rraSettled;

  /// Taken back: another device's earlier claim covered these units.
  final bool voided;
  final String? destVariantId;

  String get field => '$fieldPrefix$id';

  TransferReceiptClaim copyWith({
    bool? credited,
    bool? voided,
    String? destVariantId,
    String? stockId,
    bool? linked,
    bool? rraSettled,
  }) =>
      TransferReceiptClaim(
        id: id,
        lineId: lineId,
        received: received,
        lost: lost,
        device: device,
        batch: batch,
        at: at,
        credited: credited ?? this.credited,
        voided: voided ?? this.voided,
        destVariantId: destVariantId ?? this.destVariantId,
        stockId: stockId ?? this.stockId,
        linked: linked ?? this.linked,
        rraSettled: rraSettled ?? this.rraSettled,
      );

  Map<String, dynamic> toMap() => {
        'line': lineId,
        'received': received,
        'lost': lost,
        'device': device,
        'batch': batch,
        'at': at.toIso8601String(),
        'credited': credited,
        'voided': voided,
        if (destVariantId != null) 'destVariantId': destVariantId,
        if (stockId != null) 'stockId': stockId,
        'linked': linked,
        'rraSettled': rraSettled,
      };

  static TransferReceiptClaim? fromField(String field, dynamic value) {
    if (!field.startsWith(fieldPrefix) || value is! Map) return null;
    final line = value['line']?.toString();
    if (line == null || line.isEmpty) return null;
    return TransferReceiptClaim(
      id: field.substring(fieldPrefix.length),
      lineId: line,
      received: (value['received'] as num?)?.toInt() ?? 0,
      lost: (value['lost'] as num?)?.toInt() ?? 0,
      device: value['device']?.toString() ?? '',
      batch: value['batch']?.toString() ?? '',
      at: DateTime.tryParse(value['at']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      credited: value['credited'] == true,
      voided: value['voided'] == true,
      destVariantId: value['destVariantId']?.toString(),
      stockId: value['stockId']?.toString(),
      // Claims saved before this field existed were linked with the credit.
      linked: value['linked'] != false,
      rraSettled: value['rraSettled'] != false,
    );
  }

  /// Every claim on a document, oldest first (ties by id), so all devices
  /// agree which claim came first.
  static List<TransferReceiptClaim> parseDocument(Map<dynamic, dynamic> doc) {
    final out = <TransferReceiptClaim>[];
    doc.forEach((key, value) {
      final claim = fromField(key.toString(), value);
      if (claim != null) out.add(claim);
    });
    out.sort((a, b) {
      final byTime = a.at.compareTo(b.at);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return out;
  }

  /// Per line totals of the claims that stand (not voided).
  static Map<String, TransferLineReceipt> aggregate(
    Iterable<TransferReceiptClaim> claims,
  ) {
    final out = <String, TransferLineReceipt>{};
    for (final c in claims) {
      if (c.voided) continue;
      final prev = out[c.lineId] ?? const TransferLineReceipt();
      out[c.lineId] = TransferLineReceipt(
        received: prev.received + c.received,
        lost: prev.lost + c.lost,
        destVariantId: c.destVariantId ?? prev.destVariantId,
      );
    }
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

  /// Takes back a duplicate `04` (RRA `16`, outgoing adjustment) at the
  /// receiver, when two devices received the same units.
  static const String reverseKind = 'reverse';

  static const String pending = 'pending';

  /// Being posted right now, by the device in [attemptedAt]'s lease.
  static const String posting = 'posting';
  static const String synced = 'synced';
  static const String failed = 'failed';

  /// Never posted: every line was taken back before it went to RRA.
  static const String dropped = 'dropped';

  /// How long a [posting] leg is left alone by other sweeps.
  static const Duration postingLease = Duration(minutes: 2);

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

  /// Nothing left to post: synced, or dropped before posting.
  bool get isDone => isSynced || status == dropped;

  /// Another sweep is posting it and its lease has not run out.
  bool isLeased(DateTime now) =>
      status == posting &&
      attemptedAt != null &&
      now.difference(attemptedAt!) < postingLease;

  TransferRraLeg copyWith({
    String? status,
    String? error,
    DateTime? attemptedAt,
    List<TransferRraLegLine>? lines,
  }) =>
      TransferRraLeg(
        id: id,
        kind: kind,
        branchId: branchId,
        sarNo: sarNo,
        orgSarNo: orgSarNo,
        lines: lines ?? this.lines,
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
