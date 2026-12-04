// ignore_for_file: unused_result

import 'dart:async';

import 'package:flipper_dashboard/mixins/base_cart_mixin.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/selected_provider.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_routing/app.dialogs.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_dashboard/dialog_status.dart';
import 'package:stacked_services/stacked_services.dart';

mixin CartPreviewMixin<T extends ConsumerStatefulWidget>
    on ConsumerState<T>, BaseCartMixin<T> {
  Future<void> previewOrOrder({
    bool isShopingFromWareHouse = true,
    required FinanceProvider financeOption,
    required ITransaction transaction,
  }) async {
    ref.read(previewingCart.notifier).state = !ref.read(previewingCart);

    if (!isShopingFromWareHouse) return;

    try {
      await _processWarehouseOrder(transaction, financeOption);
    } catch (e, s) {
      talker.info(e);
      talker.error(s);
      rethrow;
    }
  }

  Future<void> _processWarehouseOrder(
    ITransaction transaction,
    FinanceProvider financeOption,
  ) async {
    final items = await _getActiveTransactionItems(transaction);
    if (items.isEmpty || ref.read(previewingCart)) return;

    final deliveryNote = deliveryNoteCotroller.text;
    final supplier = ref.read(selectedSupplierProvider);
    if (supplier == null || supplier.serverId == null) {
      final dialogService = locator<DialogService>();
      dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: FlipperL10n.current.orderingSelectSupplierFirst,
        data: {'status': InfoDialogStatus.error},
      );
      return; // Return void to match the expected return type
    }

    if (supplier.serverId == ProxyService.box.getBranchId()) {
      final dialogService = locator<DialogService>();
      dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: FlipperL10n.current.orderingCannotOrderFromYourself,
        data: {'status': InfoDialogStatus.error},
      );
      return; // Return void to match the expected return type
    }
    await ProxyService.getStrategy(Strategy.capella).createStockRequest(
      items,
      mainBranchId: supplier.id,
      mainBranchName: supplier.name,
      subBranchId: ProxyService.box.getBranchId()!,
      deliveryNote: deliveryNote,
      financingId: financeOption.id,
    );

    await _finalizeOrder(items, transaction);
  }

  Future<void> _finalizeOrder(
    List<TransactionItem> items,
    ITransaction transaction,
  ) async {
    await _markItemsAsDone(items, transaction);
    await _changeTransactionStatus(transaction: transaction);
    await refreshTransactionItems(transactionId: transaction.id);
  }

  Future<List<TransactionItem>> _getActiveTransactionItems(
    ITransaction transaction,
  ) async {
    return await ProxyService.getStrategy(Strategy.capella).transactionItems(
      branchId: (await ProxyService.getStrategy(
        Strategy.capella,
      ).activeBranch(branchId: ProxyService.box.getBranchId()!)).id,
      transactionId: transaction.id,
      doneWithTransaction: false,
      active: true,
    );
  }

  Future<void> _markItemsAsDone(
    List<TransactionItem> items,
    dynamic pendingTransaction,
  ) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).markItemAsDoneWithTransaction(
      isDoneWithTransaction: true,
      inactiveItems: items,
      ignoreForReport: false,
      pendingTransaction: pendingTransaction,
    );
  }

  Future<void> _changeTransactionStatus({
    required ITransaction transaction,
  }) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).updateTransaction(transaction: transaction, status: ORDERING);
  }
}
