import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/proxy.dart';
import 'package:riverpod/riverpod.dart' show FutureProvider;
import 'package:riverpod_annotation/riverpod_annotation.dart';
part 'transaction_items_provider.g.dart';

@riverpod
Future<List<TransactionItem>> transactionItems(
  Ref ref, {
  String? transactionId,
  String? requestId,
  String? branchId,
  bool fetchRemote = false,
  bool doneWithTransaction = false,
}) async {
  final effectiveBranchId = branchId ?? ProxyService.box.getBranchId()!;
  return await ProxyService.getStrategy(Strategy.capella).transactionItems(
    transactionId: transactionId,
    doneWithTransaction: doneWithTransaction,
    branchId: effectiveBranchId,
    active: true,
    fetchRemote: fetchRemote,
    requestId: requestId,
  );
}

/// Every active line of one transaction, read once: no branch filter and no
/// `doneWithTransaction` filter. For showing a finished sale's lines, which
/// may be flagged done (exchange returns and their new sale, transfer carts)
/// or written under another branch. [transactionItemsProvider] filters on
/// both, for carts.
final transactionLinesProvider = FutureProvider.autoDispose
    .family<List<TransactionItem>, String>(
      (ref, transactionId) async => await ProxyService.getStrategy(
        Strategy.capella,
      ).transactionItems(transactionId: transactionId, active: true),
    );

@riverpod
Stream<List<TransactionItem>> transactionItemsStream(
  Ref ref, {
  String? transactionId,
  String? branchId,
  String? requestId,
  bool fetchRemote = false,
  bool doneWithTransaction = false,
  bool forceRealData = true,
}) {
  final effectiveBranchId = branchId ?? ProxyService.box.getBranchId();
  return ProxyService.getStrategy(Strategy.capella).transactionItemsStreams(
    branchId: effectiveBranchId,
    transactionId: transactionId,
    doneWithTransaction: doneWithTransaction,
    active: true,
    requestId: requestId,
    fetchRemote: fetchRemote,
    forceRealData: forceRealData,
  );
}
