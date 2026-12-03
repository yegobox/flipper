import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

/// Reads a provider once: `ref.read` of a widget or a container.
typedef TransferCartRead = T Function<T>(ProviderListenable<T> provider);

/// Whether [before] and [after] hold the same lines: each line id with the
/// same total quantity.
bool sameTransferLines(
  List<TransactionItem> before,
  List<TransactionItem> after,
) {
  Map<String, double> byId(List<TransactionItem> lines) {
    final out = <String, double>{};
    for (final line in lines) {
      out[line.id] = (out[line.id] ?? 0) + line.qty.toDouble();
    }
    return out;
  }

  final a = byId(before);
  final b = byId(after);
  if (a.length != b.length) return false;
  return a.entries.every((e) => b[e.key] == e.value);
}

/// Whether the sale cart [transactionId], whose lines were [items] before the
/// dispatch sheet opened, is still this till's and unchanged now the sheet
/// has closed.
///
/// The sheet waits on a person. Meanwhile another till can take the pinned
/// ticket over, or lines can change; sending the old [items] then would move
/// stock, and post RRA, for a cart that is no longer the one shown. Callers
/// stop before any write when this is false. [activeOnly] matches callers
/// that leave out inactive lines.
bool transferCartStillOurs(
  TransferCartRead read, {
  required String transactionId,
  required List<TransactionItem> items,
  bool activeOnly = false,
}) {
  if (read(pinnedCartTakenOverIdProvider) == transactionId) return false;
  if (read(posCartPendingTransactionIdProvider(false)) != transactionId) {
    return false;
  }
  final now = read(posCartDisplayItemsProvider);
  return sameTransferLines(
    items,
    activeOnly ? now.where((i) => i.active != false).toList() : now,
  );
}
