// ignore_for_file: unused_result

import 'dart:async';

import 'package:flipper_dashboard/SnackBarMixin.dart';
import 'package:flipper_dashboard/TextEditingControllersMixin.dart';
import 'package:flipper_dashboard/dialog_status.dart';
import 'package:flipper_dashboard/mixins/previewCart.dart'
    show awaitQueuedCartWritesWhileProgressing;
import 'package:flipper_dashboard/transaction_item_adder_persist.dart'
    show awaitQueuedCartWrites;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/cached_pending_cart_transaction_provider.dart';
import 'package:flipper_models/providers/optimistic_cart_provider.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/selected_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.dialogs.dart';

/// The purchase cart Place order acts on: the one the cart panel shows.
///
/// The pending-cart stream emits the newest PENDING purchase row, which can be
/// an empty one minted a moment ago, while the panel keeps the cart that has
/// lines ([shouldAdoptEmittedPendingCart]). Ordering from the stream's row
/// read no lines and said "The cart is empty" over a full cart.
///
/// [shownId] is the panel's cart ([posCartPendingTransactionIdProvider]);
/// [screen] is what the screen was built with; [load] fetches a row by id.
@visibleForTesting
Future<ITransaction?> resolveOrderingCart({
  required ITransaction? screen,
  required String? shownId,
  ITransaction? cached,
  required Future<ITransaction?> Function(String id) load,
}) async {
  if (shownId != null && shownId.isNotEmpty) {
    if (screen?.id == shownId) return screen;
    if (cached?.id == shownId) return cached;
    final loaded = await load(shownId);
    if (loaded != null) return loaded;
  }
  return screen ?? cached;
}

class OrderingViewModel extends ProductViewModel
    with TextEditingControllersMixin, SnackBarMixin {
  final _dialogService = locator<DialogService>();
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  void setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  Future<void> handlePreviewCart(
    WidgetRef ref,
    int orderCount,
    ITransaction transaction,
    bool isOrdering,
    BuildContext context,
  ) async {
    final supplier = ref.read(selectedSupplierProvider);
    if (supplier == null) {
      _dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: FlipperL10n.current.orderingSelectSupplierFirst,
        data: {'status': InfoDialogStatus.error},
      );
      return;
    }

    // Check if serverId is null or invalid before comparing
    if (supplier.serverId == null) {
      _dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: FlipperL10n.current.orderingSupplierInvalidId,
        data: {'status': InfoDialogStatus.error},
      );
      return;
    }

    if (supplier.serverId == ProxyService.box.getBranchId()) {
      _dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: FlipperL10n.current.orderingCannotOrderFromYourself,
        data: {'status': InfoDialogStatus.error},
      );
      return;
    }
    if (orderCount > 0) {
      final isPreviewing = ref.read(previewingCart.notifier).state;
      if (!isPreviewing) {
        ref.read(previewingCart.notifier).state = true;
      }
    } else {
      showCustomSnackBar(context, FlipperL10n.current.orderingCartIsEmpty);
    }
  }

  /// Places the order and notifies the supplier.
  ///
  /// Returns true only when the order actually went out, so a caller that
  /// renders its own confirmation (the desktop purchase-order screen shows one
  /// in place of the cart) can tell success from a handled failure. Pass
  /// [showSuccessDialog] false in that case — otherwise the operator is told
  /// twice, once in a modal and once on the screen behind it.
  Future<bool> handleOrderPlacement(
    WidgetRef ref,

    /// The cart the screen was built with; null while it is still loading.
    /// The cart the panel shows wins (see [resolveOrderingCart]).
    ITransaction? screenTransaction,
    bool isOrdering,

    /// Null when the business has no finance provider configured.
    /// `createStockRequest` takes `financingId` as optional, so the order is
    /// still valid — it simply carries no financing.
    FinanceProvider? financeOption,
    BuildContext context, {
    bool showSuccessDialog = true,
  }) async {
    try {
      setLoading(true);

      // Lines tapped a moment ago may still be on their way to the database;
      // the read below must see them.
      await awaitQueuedCartWritesWhileProgressing(
        ref.read(optimisticCartProvider.notifier),
      );
      try {
        await awaitQueuedCartWrites().timeout(const Duration(seconds: 5));
      } on TimeoutException {
        // Read what is there; an empty read is reported below.
      }

      final transaction = await resolveOrderingCart(
        screen: screenTransaction,
        shownId: ref.read(posCartPendingTransactionIdProvider(isOrdering)),
        cached: ref.read(cachedPendingCartTransactionProvider(isOrdering)),
        load: (id) =>
            ProxyService.getStrategy(Strategy.capella).getTransaction(id: id),
      );
      if (transaction == null) {
        throw Exception(FlipperL10n.current.orderingCartEmptyAddProduct);
      }

      // Place the order
      await placeFinalOrder(
        ref: ref,
        transaction: transaction,
        financeOption: financeOption,
      );

      // Send SMS notification
      final items = await ProxyService.strategy.transactionItems(
        transactionId: transaction.id,
      );
      final itemCount = items.length;
      final totalAmount = items.fold(
        0.0,
        (sum, item) => sum + (item.qty * item.price),
      );

      final orderDetails = FlipperL10n.current.orderingSmsNewOrder(
        itemCount,
        totalAmount.toCurrencyFormatted(
          symbol: ProxyService.box.defaultCurrency(),
        ),
      );

      final supplier = ref.read(selectedSupplierProvider);
      if (supplier == null || supplier.serverId == null) {
        setLoading(false);
        _dialogService.showCustomDialog(
          variant: DialogType.info,
          title: FlipperL10n.current.error,
          description: FlipperL10n.current.orderingSelectSupplierFirst,
          data: {'status': InfoDialogStatus.error},
        );
        return false;
      }

      transaction.supplierId = supplier.serverId!;
      await ProxyService.getStrategy(Strategy.capella).updateTransaction(
        transaction: transaction,
        supplierId: supplier.serverId!,
      );
      final requesterBranchId = ProxyService.box.getBranchId()!;

      // Get requester's phone number from their branch config
      final requesterConfig = await SmsNotificationService.getBranchSmsConfig(
        requesterBranchId,
      );
      final requesterPhone = requesterConfig?.smsPhoneNumber ?? '';

      // Send SMS to both requester and receiver
      await SmsNotificationService.sendOrderRequestNotification(
        receiverBranchId: supplier.id,
        orderDetails: orderDetails,
        requesterPhone: requesterPhone,
      );

      // Refresh the transaction state
      // ignore:
      ref.refresh(pendingTransactionStreamProvider(isExpense: isOrdering));
      if (showSuccessDialog) {
        await _dialogService.showCustomDialog(
          variant: DialogType.info,
          title: FlipperL10n.current.orderingPlacedTitle,
          description: FlipperL10n.current.orderingPlacedDescription,
          data: {'status': InfoDialogStatus.success},
        );
      }

      // Switch back to product list AFTER success modal is closed
      ref.read(previewingCart.notifier).state = false;

      // Left true on the success path before, which stuck the placing state on
      // whichever button the operator had pressed.
      setLoading(false);

      if (showSuccessDialog) {
        showCustomSnackBar(context, FlipperL10n.current.orderingPlacedSnack);
      }
      return true;
    } catch (e) {
      setLoading(false);
      _dialogService.showCustomDialog(
        variant: DialogType.info,
        title: FlipperL10n.current.error,
        description: e.toString(),
        data: {'status': InfoDialogStatus.error},
      );
      talker.error(e);
      return false;
    }
  }

  /// Copied and adapted from PreviewCartMixin
  Future<void> placeFinalOrder({
    required WidgetRef ref,
    bool isShoppingFromWareHouse = true,
    required ITransaction transaction,
    required FinanceProvider? financeOption,
  }) async {
    if (!isShoppingFromWareHouse) {
      return;
    }

    try {
      String deliveryNote = deliveryNoteCotroller.text;

      final items = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            branchId: (await ProxyService.strategy.activeBranch(
              branchId: ProxyService.box.getBranchId()!,
            )).id,
            transactionId: transaction.id,
            doneWithTransaction: false,
            active: true,
          );

      if (items.isEmpty) {
        talker.warning('Ordering: no lines on purchase cart ${transaction.id}');
        // Returning quietly here let the caller go on to "Order Placed
        // Successfully" over an order that was never created.
        throw Exception(FlipperL10n.current.orderingCartEmptyAddProduct);
      }

      final supplier = ref.read(selectedSupplierProvider);
      if (supplier == null || supplier.serverId == null) {
        throw Exception(FlipperL10n.current.orderingSelectSupplierFirst);
      }

      // ignore: unused_local_variable
      String orderId = await ProxyService.getStrategy(Strategy.capella)
          .createStockRequest(
            items,
            mainBranchId: supplier.id,
            subBranchId: ProxyService.box.getBranchId()!,
            deliveryNote: deliveryNote,
            orderNote: null,
            financingId: financeOption?.id,
          );
      await _markItemsAsDone(items, transaction);
      await _changeTransactionStatus(transaction: transaction);
      await _refreshTransactionItems(ref: ref, transactionId: transaction.id);
    } catch (e, s) {
      talker.info(e);
      talker.error(s);
      rethrow;
    }
  }

  FutureOr<void> _changeTransactionStatus({
    required ITransaction transaction,
  }) async {
    await ProxyService.getStrategy(
      Strategy.capella,
    ).updateTransaction(transaction: transaction, status: ORDERING);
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

  Future<void> _refreshTransactionItems({
    required WidgetRef ref,
    required String transactionId,
  }) async {
    ref.refresh(transactionItemsProvider(transactionId: transactionId));

    ref.refresh(pendingTransactionStreamProvider(isExpense: false));

    /// get new transaction id
    ref.refresh(pendingTransactionStreamProvider(isExpense: false));

    ref.refresh(transactionItemsProvider(transactionId: transactionId));
  }

  /// Copied and adapted from Refresh mixin
  Future<void> refreshTransactionItems({
    required WidgetRef ref,
    required String transactionId,
  }) async {
    try {
      /// clear the current cart
      ref.refresh(transactionItemsProvider(transactionId: transactionId));

      ref.read(loadingProvider.notifier).stopLoading();
    } catch (e) {}
  }
}
