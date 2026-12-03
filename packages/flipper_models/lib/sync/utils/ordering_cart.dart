import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';

/// Reads one transaction by id on a branch (Capella's `getTransaction`).
typedef OrderingCartLookup =
    Future<ITransaction?> Function({String? id, String? branchId});

/// Whether [row] can be placed as this branch's purchase order: a pending
/// purchase cart (`isExpense`) on [branchId].
///
/// The id the cart panel shows can be a pinned POS sale (a resumed ticket):
/// placing that would turn the sale into a stock request.
bool isOrderingCart(ITransaction? row, {required String? branchId}) =>
    row != null &&
    row.isExpense == true &&
    row.status == PENDING &&
    branchId != null &&
    branchId.isNotEmpty &&
    row.branchId == branchId;

/// The purchase cart to place: the one the cart panel shows ([shownId]),
/// taken from [screen] or [cached] when either holds it, else read by id on
/// [branchId]. Falls back to [screen], then [cached]. Only a row that passes
/// [isOrderingCart] is ever returned.
///
/// The screen can hold a newer, empty pending row than the one the panel
/// shows (with the lines), which is what "The cart is empty" came from.
Future<ITransaction?> resolveOrderingCart({
  required ITransaction? screen,
  required String? shownId,
  ITransaction? cached,
  required String? branchId,
  required OrderingCartLookup getTransaction,
}) async {
  bool ok(ITransaction? row) => isOrderingCart(row, branchId: branchId);

  if (shownId != null && shownId.isNotEmpty) {
    if (screen?.id == shownId && ok(screen)) return screen;
    if (cached?.id == shownId && ok(cached)) return cached;
    if (branchId != null && branchId.isNotEmpty) {
      final loaded = await getTransaction(id: shownId, branchId: branchId);
      if (ok(loaded)) return loaded;
    }
  }
  if (ok(screen)) return screen;
  if (ok(cached)) return cached;
  return null;
}
