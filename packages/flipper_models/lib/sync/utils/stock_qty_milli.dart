/// Dual-field stock qty: register doubles (`currentStock`) + Ditto COUNTER milli-units.
///
/// Scale supports fractional POS qty (e.g. 2.5 kg → 2500). Never put milli into an
/// untyped `INSERT … DOCUMENTS` map — that would create a register, not a COUNTER.
const int stockQtyMilliScale = 1000;

/// Ditto field name for the settable COUNTER (new clients only).
const String stockCurrentStockMilliField = 'currentStockMilli';

/// Ditto register written beside `currentStock` by every client that keeps the
/// COUNTER and the registers in step: `toMilli(currentStock)` at the moment it
/// wrote them. A register whose stamp does not match it was written by someone
/// else (an older till, or an untyped document upsert), see
/// [stockMilliPrepAction].
const String stockQtyStampField = 'qtyStampMilli';

/// Field on a stored sale line, set (before the deduct) by the attempt that
/// takes its stock out.
const String saleLineStockClaimField = 'stockDeductClaimedAt';

/// `qty * 1000`, rounded to nearest int (3 decimal places of stock qty).
int toMilli(num qty) => (qty.toDouble() * stockQtyMilliScale).round();

/// Counter int → display/RRA double.
double fromMilli(int milli) => milli / stockQtyMilliScale;

/// Parse a Ditto SELECT value for [stockCurrentStockMilliField] (COUNTER → int).
int? parseStockMilli(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String)
    return int.tryParse(value) ?? double.tryParse(value)?.round();
  // Some SDKs surface counters as `{ value: N }` / nested maps.
  if (value is Map) {
    final inner = value['value'] ?? value['counter'] ?? value['amount'];
    return parseStockMilli(inner);
  }
  return null;
}

/// What a new client must do before INCREMENT/RESTART with business intent.
enum StockMilliPrepAction {
  /// Counter matches register milli — proceed.
  none,

  /// Field missing — seed with [APPLY … RESTART WITH registerMilli].
  seed,

  /// The register was written by someone who does not maintain the COUNTER
  /// (an older till, an untyped upsert): restart the counter from it.
  reconcileFromRegister,

  /// The register is only a lagging copy of an earlier COUNTER value, written
  /// by a client that stamps it: the COUNTER is right (it merges every till's
  /// increments), the register is stale. Leave the COUNTER alone.
  counterWins,
}

/// Coexistence prep: old tills only SET registers; new tills seed/reconcile then op.
///
/// [registerStampMilli] is the register's [stockQtyStampField]. Registers merge
/// last-writer-wins while the COUNTER merges increments, so with several tills
/// selling the register routinely trails the COUNTER. Restarting the COUNTER
/// from such a register (the old behaviour) dropped other tills' sales or head
/// office's additions, which is how stock drifted both up and down. A stamp
/// equal to the register means a counter-aware client wrote it, so the
/// disagreement is lag and the COUNTER wins. Without a stamp, or with one that
/// differs, someone else changed the register and it still wins, exactly as
/// before.
StockMilliPrepAction stockMilliPrepAction({
  required int? milli,
  required double registerQty,
  int? registerStampMilli,
}) {
  final registerMilli = toMilli(registerQty);
  if (milli == null) return StockMilliPrepAction.seed;
  if (milli == registerMilli) return StockMilliPrepAction.none;
  if (registerStampMilli != null && registerStampMilli == registerMilli) {
    return StockMilliPrepAction.counterWins;
  }
  return StockMilliPrepAction.reconcileFromRegister;
}

/// Effective on-hand milli after prep: the COUNTER when it wins, otherwise the
/// register (a seed or a restart from it).
int stockMilliAfterPrep({
  required int? milli,
  required double registerQty,
  int? registerStampMilli,
}) {
  final action = stockMilliPrepAction(
    milli: milli,
    registerQty: registerQty,
    registerStampMilli: registerStampMilli,
  );
  if (action == StockMilliPrepAction.counterWins) return milli!;
  return toMilli(registerQty);
}

/// The register write that keeps old readers and the stamp in step with
/// [milli]. Always pass these three together, in one statement, so the stamp
/// and the register cannot come from different writers.
Map<String, dynamic> stockRegisterWriteArgs(int milli) => {
  'currentStock': fromMilli(milli),
  'rsdQty': fromMilli(milli),
  stockQtyStampField: milli,
};

/// An operator-set quantity as a movement: the change that takes the quantity
/// the operator **saw** ([observedQty]) to the one they **chose** ([targetQty]).
///
/// Applying this as an INCREMENT (never a RESTART to [targetQty]) keeps every
/// sale, purchase or transfer that landed after the operator looked: an absolute
/// set discards them, which is how a remote edit or recount left tills too high
/// or too low. A shop that sold 3 while Kigali recounted 10 → 12 ends on
/// on-hand + 2, not on 12.
int operatorSetDeltaMilli({
  required double observedQty,
  required double targetQty,
}) => toMilli(targetQty) - toMilli(observedQty);

/// Clamp a positive deduct so on-hand does not go below zero.
int clampDeductMilli({required int availableMilli, required int deductMilli}) {
  if (deductMilli <= 0) return 0;
  if (availableMilli <= 0) return 0;
  return deductMilli > availableMilli ? availableMilli : deductMilli;
}

// --- DQL (STRICT_MODE requires COLLECTION + COUNTER declaration) ---

String stockSelectWithMilliDql({required String whereClause}) =>
    'SELECT * FROM COLLECTION stocks ($stockCurrentStockMilliField COUNTER) '
    'WHERE $whereClause';

String stockRestartMilliDql() =>
    'UPDATE COLLECTION stocks ($stockCurrentStockMilliField COUNTER) '
    'APPLY $stockCurrentStockMilliField RESTART WITH :milli '
    'WHERE _id = :stockId OR id = :stockId';

String stockIncrementMilliDql() =>
    'UPDATE COLLECTION stocks ($stockCurrentStockMilliField COUNTER) '
    'APPLY $stockCurrentStockMilliField INCREMENT BY :delta '
    'WHERE _id = :stockId OR id = :stockId';

/// Arguments: `stockId` plus [stockRegisterWriteArgs].
String stockDualWriteRegistersDql() =>
    'UPDATE stocks SET currentStock = :currentStock, rsdQty = :rsdQty, '
    '$stockQtyStampField = :$stockQtyStampField '
    'WHERE _id = :stockId OR id = :stockId';

/// Seed or absolute-set the milli COUNTER after a register-only DOCUMENTS insert.
///
/// Never put [stockCurrentStockMilliField] in an untyped JSON upsert — that creates
/// a register. Pass Capella `ditto.store`.
Future<void> applyStockMilliRestartOnStore(
  dynamic store, {
  required String stockId,
  required double qty,
}) async {
  await store.execute(
    stockRestartMilliDql(),
    arguments: {'stockId': stockId, 'milli': toMilli(qty)},
  );
}

/// Seed milli only when the COUNTER field is absent (safe for re-upsert sync paths).
Future<void> seedStockMilliIfAbsentOnStore(
  dynamic store, {
  required String stockId,
  required double qty,
}) async {
  final result = await store.execute(
    stockSelectWithMilliDql(
      whereClause: '_id = :stockId OR id = :stockId LIMIT 1',
    ),
    arguments: {'stockId': stockId},
  );
  if (result.items.isEmpty) {
    await applyStockMilliRestartOnStore(store, stockId: stockId, qty: qty);
    return;
  }
  final data = Map<String, dynamic>.from(result.items.first.value);
  if (parseStockMilli(data[stockCurrentStockMilliField]) == null) {
    final register = data['currentStock'];
    final seedQty = register is num ? register.toDouble() : qty;
    await applyStockMilliRestartOnStore(store, stockId: stockId, qty: seedQty);
  }
}
