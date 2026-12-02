import 'package:flipper_dashboard/utils/branch_transfer_stock.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/branch_transfer_rra.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:uuid/uuid.dart';
import 'dart:async';
import 'package:flipper_ui/snack_bar_utils.dart';

mixin StockRequestApprovalLogic {
  /// Requests being approved on this device right now.
  static final Set<String> _approving = <String>{};

  /// Stock quantities and transfer mutations must use Capella/Ditto — the same
  /// source as POS catalog tiles. Default [ProxyService.strategy] on native is
  /// Brick/CoreSync, whose variant→stock association often lags.
  DatabaseSyncInterface get _capella =>
      ProxyService.getStrategy(Strategy.capella);

  /// Returns true when approval is finalized; false when left pending/unapproved.
  /// Unexpected failures are surfaced via snackbar then rethrown.
  ///
  /// When [suppressCompletionSnackbars] is true (e.g. POS auto-approve), success
  /// toasts are left to the caller; EBM soft-failures are still shown.
  Future<bool> approveRequest({
    required InventoryRequest request,
    required BuildContext context,
    bool suppressCompletionSnackbars = false,

    /// False for bulk approval: lines short of stock are left for later
    /// instead of opening the partial-approval dialog per request; [report]
    /// then says the request needs attention.
    bool askForPartial = true,
    ApprovalReport? report,
  }) async {
    // One approval per request at a time on this device: a double tap, or the
    // bulk bar and a row, must not both pass the status check below and move
    // stock twice.
    if (!_approving.add(request.id)) {
      // Not a failure: another approval of it is under way here.
      report?.needsAttention = true;
      if (context.mounted) {
        _showSnackBar(
          message: context.flipperL10n.stockApprovalInProgress,
          context: context,
          isError: true,
        );
      }
      return false;
    }
    try {
      return await _approve(
        request: request,
        context: context,
        suppressCompletionSnackbars: suppressCompletionSnackbars,
        askForPartial: askForPartial,
        report: report,
      );
    } finally {
      _approving.remove(request.id);
    }
  }

  Future<bool> _approve({
    required InventoryRequest request,
    required BuildContext context,
    required bool suppressCompletionSnackbars,
    required bool askForPartial,
    ApprovalReport? report,
  }) async {
    var loadingVisible = false;
    try {
      // Re-read before moving stock: a second device, a double tap or the bulk
      // bar may already have approved this request, and the copy on screen can
      // carry stale quantityApproved values.
      final fresh = (await _capella.requests(
        requestId: request.id,
      )).firstOrNull;
      if (fresh != null && !isApprovableRequestStatus(fresh.status)) {
        // Not a failure: it was approved, rejected or voided elsewhere.
        report?.needsAttention = true;
        if (context.mounted) {
          _showSnackBar(
            message: context.flipperL10n.stockApprovalAlreadyHandled,
            context: context,
            isError: true,
          );
        }
        return false;
      }
      if (!context.mounted) return false;

      _showLoadingDialog(context);
      loadingVisible = true;

      // Prefer embedded stock_request items (source of truth for approval qty).
      // Table rows may lag or omit quantityRequested until linked fully.
      List<TransactionItem> items = _resolveRequestItemsForApproval(
        fresh ?? request,
      );

      if (items.isEmpty) {
        final fromTable = await ProxyService.getStrategy(
          Strategy.capella,
        ).transactionItems(requestId: request.id);
        items = fromTable
            .map(
              (i) => i.copyWith(
                quantityRequested:
                    i.quantityRequested ?? i.qty.round().clamp(1, 1 << 30),
              ),
            )
            .toList();
      }

      if (items.isEmpty) {
        loadingVisible = _dismissLoadingIfShown(context, loadingVisible);
        _showSnackBar(
          message: context.flipperL10n.stockApprovalNoItems,
          context: context,
        );
        return false;
      }

      // One line at a time: each line rewrites the request's transactionItems
      // array (read-modify-write), so lines approved in parallel overwrote each
      // other's quantityApproved.
      final itemApprovalResults = <_ItemApprovalResult>[];
      for (final item in items) {
        itemApprovalResults.add(
          await _processItemApproval(
            item: item,
            request: request,
            subBranchId: request.subBranchId!,
            sourceBranchId: request.mainBranchId ?? request.subBranchId!,
          ),
        );
      }

      final List<TransactionItem> itemsNeedingApproval = [];
      final List<BranchTransferApprovedLine> rraLines = [];
      bool isFullyApproved = true;

      for (var i = 0; i < items.length; i++) {
        final result = itemApprovalResults[i];
        if (result.line != null) {
          rraLines.add(result.line!);
        }
        if (!result.ok) {
          isFullyApproved = false;
          itemsNeedingApproval.add(items[i]);
        }
      }

      loadingVisible = _dismissLoadingIfShown(context, loadingVisible);

      if (!isFullyApproved && !askForPartial) {
        // Bulk: send what there is stock for on each short line (no dialog);
        // the rest waits for a person.
        report?.needsAttention = true;
        for (final item in itemsNeedingApproval) {
          try {
            final line = await _approveItem(
              item: item,
              subBranchId: request.subBranchId!,
              sourceBranchId: request.mainBranchId ?? request.subBranchId!,
              request: request,
            );
            if (line != null) rraLines.add(line);
          } catch (e, s) {
            talker.error('Bulk: short line ${item.name} not sent', e, s);
          }
        }
      } else if (!isFullyApproved) {
        final partial = await _handlePartialApproval(
          items: itemsNeedingApproval,
          request: request,
          context: context,
        );

        if (!partial.ok) return false;
        rraLines.addAll(partial.lines);
      }

      // Same source as approveSingleItem: Capella embedded items after writes.
      final refreshed = (await ProxyService.getStrategy(
        Strategy.capella,
      ).requests(requestId: request.id)).firstOrNull;
      final List<TransactionItem> approvedItems =
          refreshed?.transactionItems ??
          await ProxyService.getStrategy(
            Strategy.capella,
          ).transactionItems(requestId: request.id);

      final anyProcessed =
          itemApprovalResults.any((r) => r.ok) || rraLines.isNotEmpty;
      if (!anyProcessed &&
          !_atLeastOneItemApproved(approvedItems) &&
          !_atLeastOneItemApproved(items)) {
        // Not a failure: no line has stock to send yet.
        report?.needsAttention = true;
        _showSnackBar(
          message: context.flipperL10n.stockApprovalAtLeastOne,
          context: context,
          isError: true,
        );
        return false;
      }

      final bool fullyFromEmbedded =
          approvedItems.isNotEmpty &&
          approvedItems.every(
            (item) =>
                (item.quantityApproved ?? 0) >= (item.quantityRequested ?? 0) &&
                (item.quantityRequested ?? 0) > 0,
          );

      await _finalizeApproval(
        request: refreshed ?? request,
        isFullyApproved: isFullyApproved || fullyFromEmbedded,
        context: context,
        rraLines: rraLines,
        suppressCompletionSnackbars: suppressCompletionSnackbars,
      );
      return true;
    } catch (e, s) {
      talker.error('Error in approveRequest', e, s);
      _dismissLoadingIfShown(context, loadingVisible);
      if (context.mounted) {
        _showSnackBar(
          message: context.flipperL10n.stockApprovalProcessError,
          context: context,
          isError: true,
        );
      }
      rethrow;
    }
  }

  Future<void> updateRequestedQuantity({
    required InventoryRequest request,
    required TransactionItem item,
    required int newQuantity,
    required BuildContext context,
  }) async {
    try {
      _showLoadingDialog(context);

      await _capella.updateStockRequestItem(
        requestId: request.id,
        transactionItemId: item.id,
        quantityRequested: newQuantity,
        // We don't change approval status here
      );

      if (context.mounted) {
        Navigator.of(context).pop();
        _showSnackBar(
          message: context.flipperL10n.stockApprovalQuantityUpdated,
          context: context,
        );
      }
    } catch (e, s) {
      talker.error('Error in updateRequestedQuantity', e, s);
      if (context.mounted) {
        Navigator.of(context).pop();
        _showSnackBar(
          message: context.flipperL10n.stockApprovalQuantityUpdateFailed,
          context: context,
          isError: true,
        );
      }
    }
  }

  Future<void> approveSingleItem({
    required InventoryRequest request,
    required TransactionItem item,
    required BuildContext context,
    double? quantity,
  }) async {
    var loadingVisible = false;
    try {
      _showLoadingDialog(context);
      loadingVisible = true;

      // Resolve once and reuse for the eligibility check and the approval.
      final Variant? variant = await _capella.getVariant(id: item.variantId!);

      final canApprove = await _canApproveItem(item: item, variant: variant);
      if (!canApprove) {
        loadingVisible = _dismissLoadingIfShown(context, loadingVisible);
        if (context.mounted) {
          _showSnackBar(
            message: context.flipperL10n.stockApprovalInsufficientFor(
              item.name,
            ),
            context: context,
            isError: true,
          );
        }
        return;
      }

      if (variant == null) {
        loadingVisible = _dismissLoadingIfShown(context, loadingVisible);
        if (context.mounted) {
          _showSnackBar(
            message: context.flipperL10n.stockApprovalVariantNotFoundFor(
              item.name,
            ),
            context: context,
            isError: true,
          );
        }
        return;
      }

      final double availableStock = variant.stock?.currentStock ?? 0;
      final int requestedQuantity = _remainingQty(item);

      int approvedQuantity;
      if (quantity != null) {
        approvedQuantity = quantity.toInt();
        if (approvedQuantity > requestedQuantity) {
          approvedQuantity = requestedQuantity;
        }
        if (approvedQuantity > availableStock) {
          approvedQuantity = availableStock.toInt();
          if (context.mounted) {
            toast(
              context.flipperL10n.stockApprovalAdjustedToAvailable(
                approvedQuantity.toString(),
              ),
            );
          }
        }
      } else {
        approvedQuantity = availableStock >= requestedQuantity
            ? requestedQuantity
            : availableStock.toInt();
      }

      final rraLine = await _processPartialApprovalItem(
        item: item,
        approvedQuantity: approvedQuantity,
        request: request,
        requestedVariant: variant,
      );

      // Re-fetch the request to get updated embedded items
      final updatedRequest = (await ProxyService.getStrategy(
        Strategy.capella,
      ).requests(requestId: request.id)).firstOrNull;

      if (updatedRequest != null && updatedRequest.transactionItems != null) {
        final bool isFullyApproved = updatedRequest.transactionItems!.every(
          (line) => (line.quantityApproved ?? 0) >= (_requestedQty(line)),
        );

        await _finalizeApproval(
          request: updatedRequest,
          isFullyApproved: isFullyApproved,
          context: context,
          rraLines: rraLine != null ? [rraLine] : const [],
        );
      }

      loadingVisible = _dismissLoadingIfShown(context, loadingVisible);
      if (context.mounted) {
        _showSnackBar(
          message: context.flipperL10n.stockApprovalItemApproved(item.name),
          context: context,
        );
      }
    } catch (e, s) {
      talker.error('Error in approveSingleItem', e, s);
      _dismissLoadingIfShown(context, loadingVisible);
      if (context.mounted) {
        _showSnackBar(
          message: context.flipperL10n.stockApprovalItemError,
          context: context,
          isError: true,
        );
      }
    }
  }

  int _requestedQty(TransactionItem item) {
    final requested = item.quantityRequested ?? item.qty.round();
    return requested < 1 ? 0 : requested;
  }

  /// What is still left to approve on [item]. Every approval works from this,
  /// never from the full request, so approving a partly approved request again
  /// moves only the rest.
  int _remainingQty(TransactionItem item) => remainingToApprove(
    requested: _requestedQty(item),
    approved: item.quantityApproved ?? 0,
  );

  /// [variant] lets callers pass an already-resolved variant to avoid a
  /// redundant Capella round-trip; when null it is fetched.
  Future<bool> _canApproveItem({
    required TransactionItem item,
    Variant? variant,
  }) async {
    final Variant? v =
        variant ?? await _capella.getVariant(id: item.variantId!);

    final availableStock = v?.stock?.currentStock;
    if (v == null ||
        availableStock == null ||
        (v.stock?.branchId.trim().isEmpty ?? true)) {
      return false;
    }

    final int quantityRequested = _requestedQty(item);
    final int quantityApproved = item.quantityApproved ?? 0;
    final int remainingQuantityToApprove = quantityRequested - quantityApproved;

    return remainingQuantityToApprove > 0 &&
        availableStock >= remainingQuantityToApprove;
  }

  Future<_ItemApprovalResult> _processItemApproval({
    required TransactionItem item,
    required String subBranchId,
    required String sourceBranchId,
    required InventoryRequest request,
  }) async {
    try {
      final requested = _requestedQty(item);
      if (requested < 1) {
        return const _ItemApprovalResult(ok: false);
      }

      // If the item is already fully approved, we don't need to do anything
      if ((item.quantityApproved ?? 0) >= requested) {
        // Heal DB
        await _capella.updateStockRequestItem(
          requestId: request.id,
          transactionItemId: item.id,
          quantityApproved: item.quantityApproved ?? requested,
        );
        return const _ItemApprovalResult(ok: true);
      }

      // Resolve the source variant once and thread it through validation and
      // approval. Previously each stage re-fetched the same variant (~5 Capella
      // round-trips per line item); the post-mutation reads that must reflect
      // the stock deduction stay fresh below.
      final sourceVariant = await _capella.getVariant(id: item.variantId!);

      if (await _canApproveItem(item: item, variant: sourceVariant)) {
        final line = await _approveItem(
          item: item,
          subBranchId: subBranchId,
          request: request,
          sourceBranchId: sourceBranchId,
          variant: sourceVariant,
        );
        return _ItemApprovalResult(ok: true, line: line);
      }
      return const _ItemApprovalResult(ok: false);
    } catch (e, s) {
      talker.error('Error processing item approval', e, s);
      return const _ItemApprovalResult(ok: false);
    }
  }

  Future<BranchTransferApprovedLine?> _approveItem({
    required TransactionItem item,
    required String subBranchId,
    required String sourceBranchId,
    required InventoryRequest request,
    Variant? variant,
  }) async {
    try {
      final Variant? v =
          variant ?? await _capella.getVariant(id: item.variantId!);
      if (v == null) {
        throw Exception('Variant not found');
      }

      final double availableStock = v.stock?.currentStock ?? 0;
      final int remaining = _remainingQty(item);
      final int approvedQuantity = availableStock >= remaining
          ? remaining
          : availableStock.toInt();
      if (approvedQuantity <= 0) return null;

      final line = await _processPartialApprovalItem(
        item: item,
        approvedQuantity: approvedQuantity,
        request: request,
        requestedVariant: v,
      );
      item.quantityApproved = (item.quantityApproved ?? 0) + approvedQuantity;
      item.quantityRequested ??= _requestedQty(item);
      return line;
    } catch (e, s) {
      talker.error('Error in _approveItem', e, s);
      throw Exception('Failed to approve item');
    }
  }

  Future<Stock> _createNewStockForSharedVariant({
    required Variant variant,
    required String destinationBranchId,
    required int approvedQuantity,
  }) async {
    try {
      return await applyDestinationStockDelta(
        destVariant: variant,
        destinationBranchId: destinationBranchId,
        approvedQuantity: approvedQuantity,
      );
    } catch (e, s) {
      talker.error('Error creating new stock for shared variant', e, s);
      throw Exception('Failed to create new stock for shared variant');
    }
  }

  Future<_PartialApprovalResult> _handlePartialApproval({
    required List<TransactionItem> items,
    required InventoryRequest request,
    required BuildContext context,
  }) async {
    final lines = <BranchTransferApprovedLine>[];
    final partialApprovalResult = await _showPartialApprovalDialog(
      items: items,
      request: request,
      context: context,
      outLines: lines,
    );

    if (!partialApprovalResult) {
      _showSnackBar(
        message: context.flipperL10n.stockApprovalCancelled,
        context: context,
        isError: true,
      );
      return const _PartialApprovalResult(ok: false);
    }
    return _PartialApprovalResult(ok: true, lines: lines);
  }

  /// Prefer embedded [InventoryRequest.transactionItems] (approval qty source of
  /// truth). Fall back to empty so callers can load from `transaction_items`.
  List<TransactionItem> _resolveRequestItemsForApproval(
    InventoryRequest request,
  ) {
    final embedded = request.transactionItems;
    if (embedded == null || embedded.isEmpty) return const [];
    return embedded
        .map(
          (i) => i.copyWith(
            quantityRequested:
                i.quantityRequested ?? i.qty.round().clamp(1, 1 << 30),
          ),
        )
        .toList();
  }

  //Fix: Use the List<TransactionItem> that you get after approval to validate it.
  bool _atLeastOneItemApproved(List<TransactionItem> items) {
    return items.any((item) => (item.quantityApproved ?? 0) > 0);
  }

  Future<void> _finalizeApproval({
    required InventoryRequest request,
    required bool isFullyApproved,
    required BuildContext context,
    List<BranchTransferApprovedLine> rraLines = const [],
    bool suppressCompletionSnackbars = false,
  }) async {
    try {
      await _capella.updateStockRequest(
        stockRequestId: request.id,
        updatedAt: DateTime.now().toUtc(),
        status: isFullyApproved
            ? RequestStatus.approved
            : RequestStatus.partiallyApproved,
        approvedBy: ProxyService.box
            .getUserId()
            .toString(), // Assuming userId for now, will refine
        approvedAt: DateTime.now().toUtc(),
      );

      // Send SMS notification to requester (never pop navigator here).
      try {
        // subBranchId is always the requester; request.branch is the sender in
        // the requester's own lists.
        final requesterBranchId = request.subBranchId ?? request.branch?.id;
        if (requesterBranchId != null && requesterBranchId.isNotEmpty) {
          final requesterConfig =
              await SmsNotificationService.getBranchSmsConfig(
                requesterBranchId,
              );
          final phone = requesterConfig?.smsPhoneNumber;
          if (phone != null && phone.isNotEmpty) {
            await SmsNotificationService.sendOrderRequestNotification(
              receiverBranchId: requesterBranchId,
              orderDetails: isFullyApproved
                  ? FlipperL10n.current.stockApprovalSmsApproved(
                      request.id.substring(0, 5),
                    )
                  : FlipperL10n.current.stockApprovalSmsPartiallyApproved(
                      request.id.substring(0, 5),
                    ),
              requesterPhone: phone,
            );
          }
        }
      } catch (smsError) {
        talker.error('Failed to send SMS notification: $smsError');
        // Don't show error to user as the main operation succeeded
      }

      if (rraLines.isNotEmpty) {
        final rra = await reportBranchTransferToRra(
          request: request,
          lines: rraLines,
        );
        if (!rra.succeeded && context.mounted) {
          // Soft failure: local stock already moved. Never surface Dio dumps.
          showWarningNotification(
            context,
            rra.message ?? userFacingBranchTransferRraFailure(),
          );
          return;
        }
      }

      if (!suppressCompletionSnackbars && context.mounted) {
        _showSnackBar(
          message: isFullyApproved
              ? context.flipperL10n.stockApprovalRequestApproved
              : context.flipperL10n.stockApprovalRequestPartiallyApproved,
          context: context,
        );
      }
    } catch (e, s) {
      talker.error('Error in finalizeApproval', e, s);
      if (context.mounted) {
        _showSnackBar(
          message: context.flipperL10n.stockApprovalFinalizeFailed,
          context: context,
          isError: true,
        );
      }
    }
  }

  /// Dismisses the loading dialog only when we know it is still open.
  /// Extra pops were leaving Incoming Orders and looking like an app restart.
  bool _dismissLoadingIfShown(BuildContext context, bool loadingVisible) {
    if (!loadingVisible || !context.mounted) return false;
    final navigator = Navigator.of(context, rootNavigator: true);
    if (navigator.canPop()) {
      navigator.pop();
    }
    return false;
  }

  void _showLoadingDialog(BuildContext context) {
    showDialog(
      barrierDismissible: false,
      context: context,
      useRootNavigator: true,
      builder: (context) => Dialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(
                context.flipperL10n.stockApprovalProcessing,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _showPartialApprovalDialog({
    required List<TransactionItem> items,
    required InventoryRequest request,
    required BuildContext context,
    required List<BranchTransferApprovedLine> outLines,
  }) async {
    final List<int?> approvedQuantities = List.filled(items.length, null);

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.amber),
            SizedBox(width: 8),
            Text(
              context.flipperL10n.stockApprovalPartialTitle,
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: _buildDialogContent(
          items: items,
          approvedQuantities: approvedQuantities,
        ),
        actions: [
          TextButton(
            child: Text(context.flipperL10n.cancel),
            onPressed: () => Navigator.of(context).pop(false),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            onPressed: () => _handleApproveButtonPress(
              items: items,
              approvedQuantities: approvedQuantities,
              request: request,
              context: context,
              outLines: outLines,
            ),
            child: Text(
              context.flipperL10n.stockApprovalApprove,
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    // Handle the case where the dialog is dismissed (e.g., by tapping outside)
    return result ?? false; // Return false if result is null
  }

  Widget _buildDialogContent({
    required List<TransactionItem> items,
    required List<int?> approvedQuantities,
  }) {
    return Container(
      width: double.maxFinite,
      constraints: BoxConstraints(maxHeight: 400),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            FlipperL10n.current.stockApprovalInsufficientHint,
            style: TextStyle(fontSize: 16),
          ),
          SizedBox(height: 20),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (context, index) {
                final TransactionItem item = items[index];
                return FutureBuilder<Variant?>(
                  future: _capella.getVariant(id: item.variantId!),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return CircularProgressIndicator(); // Or some loading indicator
                    } else if (snapshot.hasError) {
                      return Text(
                        FlipperL10n.current.errorMessage('${snapshot.error}'),
                      ); // Handle error
                    } else if (!snapshot.hasData || snapshot.data == null) {
                      return Text(
                        FlipperL10n.current.stockApprovalVariantNotFound,
                      ); // Handle variant not found
                    } else {
                      final Variant variant = snapshot.data!;
                      return _buildItemCard(
                        variant: variant,
                        item: item,
                        approvedQuantities: approvedQuantities,
                        index: index,
                      );
                    }
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemCard({
    required TransactionItem item,
    required List<int?> approvedQuantities,
    required Variant variant,
    required int index,
  }) {
    // Initialize the quantity when building the card
    if (approvedQuantities[index] == null) {
      approvedQuantities[index] = _calculateInitialValueAsInt(
        requested: _remainingQty(item),
        available: variant.stock!.currentStock!,
      );
    }

    return Card(
      elevation: 2,
      margin: EdgeInsets.symmetric(vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.name,
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            SizedBox(height: 12),
            _buildInfoRow(
              requested: item.quantityRequested ?? 0,
              approved: item.quantityApproved ?? 0,
              available: variant.stock!.currentStock!,
            ),
            SizedBox(height: 16),
            TextFormField(
              initialValue: approvedQuantities[index].toString(),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: FlipperL10n.current.stockApprovalApproveQuantity,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              onChanged: (value) => _updateApprovedQuantity(
                value: value,
                availableStock: variant.stock!.currentStock!,
                remaining: _remainingQty(item),
                approvedQuantities: approvedQuantities,
                index: index,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow({
    required num requested,
    required num approved,
    required double available,
  }) {
    return Row(
      children: [
        _buildInfoChip(
          label: FlipperL10n.current.stockApprovalRequested,
          value: requested.toString(),
          color: Colors.blue.shade100,
        ),
        SizedBox(width: 8),
        _buildInfoChip(
          label: FlipperL10n.current.approved,
          value: approved.toString(),
          color: Colors.green.shade100,
        ),
        SizedBox(width: 8),
        _buildInfoChip(
          label: FlipperL10n.current.stockApprovalAvailable,
          value: available.toString(),
          color: Colors.orange.shade100,
        ),
      ],
    );
  }

  Widget _buildInfoChip({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        FlipperL10n.current.stockApprovalChipValue(label, value),
        style: TextStyle(fontSize: 12),
      ),
    );
  }

  int _calculateInitialValueAsInt({
    required num requested,
    required double available,
  }) {
    return (available < requested ? available.toInt() : requested.toInt());
  }

  void _updateApprovedQuantity({
    required String value,
    required double availableStock,
    required int remaining,
    required List<int?> approvedQuantities,
    required int index,
  }) {
    final int? approvedQty = int.tryParse(value);
    if (approvedQty != null &&
        approvedQty <= availableStock &&
        approvedQty <= remaining) {
      approvedQuantities[index] = approvedQty;
    }
  }

  Future<void> _handleApproveButtonPress({
    required List<TransactionItem> items,
    required List<int?> approvedQuantities,
    required InventoryRequest request,
    required BuildContext context,
    required List<BranchTransferApprovedLine> outLines,
  }) async {
    try {
      if (!approvedQuantities.any((qty) => qty != null && qty > 0)) {
        toast(context.flipperL10n.stockApprovalPleaseApproveOne);
        return;
      }

      _showLoadingDialog(context);

      // Process each item individually
      for (int i = 0; i < items.length; i++) {
        // A line set to 0 is left for later; moving 0 units used to throw.
        if ((approvedQuantities[i] ?? 0) > 0) {
          final TransactionItem item = items[i];
          final int approvedQuantity =
              approvedQuantities[i]!; // Correctly use the approved quantity from the dialog

          final line = await _processPartialApprovalItem(
            item: item,
            approvedQuantity: approvedQuantity,
            request: request,
          );
          if (line != null) outLines.add(line);
        }
      }

      if (context.mounted) {
        Navigator.of(context).pop(true); // Close approval dialog with success
      }
    } catch (e, s) {
      talker.error('Error in handleApproveButtonPress', e, s);
      if (context.mounted) {
        Navigator.of(context).pop(); // Dismiss loading dialog
        _showSnackBar(
          message: context.flipperL10n.stockApprovalProcessFailed,
          context: context,
          isError: true,
        );
      }
    }
  }

  /// Applies local Capella stock move for [approvedQuantity] and returns an RRA line
  /// with post-move source/dest variants when both can be resolved.
  Future<BranchTransferApprovedLine?> _processPartialApprovalItem({
    required TransactionItem item,
    required int approvedQuantity,
    required InventoryRequest request,
    Variant? requestedVariant,
  }) async {
    if (approvedQuantity <= 0) return null;
    try {
      final Variant? reqVariant =
          requestedVariant ?? await _capella.getVariant(id: item.variantId!);

      if (reqVariant == null) {
        talker.error('Variant not found for ID: ${item.variantId!}');
        throw Exception('Variant not found');
      }

      // First handle the variant and stock creation/update
      final destVariant = await _handleVariantAndStockInternal(
        item: item,
        request: request,
        variant: reqVariant,
        approvedQuantity: approvedQuantity,
      );

      // Then update the main branch stock. Source stock is unchanged until this
      // call, so the already-resolved variant is safe to reuse here.
      await _updateMainBranchStock(
        variantId: reqVariant.id,
        approvedQuantity: approvedQuantity,
        isDeducting: true,
        variant: reqVariant,
      );

      // Finally update the embedded transaction item in the request
      await _capella.updateStockRequestItem(
        requestId: request.id,
        transactionItemId: item.id,
        ignoreForReport: false,
        addQuantityApproved: approvedQuantity,
      );

      // Non-VAT / non-EBM destinations are local-only — no RRA StockIO / masters.
      final destEbm = await _capella.ebm(
        branchId: request.subBranchId!,
        fetchRemote: false,
      );
      if (!destinationBranchRequiresTransferRra(destEbm)) {
        return null;
      }

      // Post-mutation reads: must reflect the stock deduction above, so these
      // are intentionally fresh (not reused from the resolved variant).
      final sourceVariant = await _capella.getVariant(id: reqVariant.id);
      final destFresh = await _capella.getVariant(id: destVariant.id);
      if (sourceVariant == null || destFresh == null) return null;

      return BranchTransferApprovedLine(
        sourceVariant: sourceVariant,
        destVariant: destFresh,
        approvedQty: approvedQuantity,
        itemName: item.name,
      );
    } catch (e, s) {
      talker.error('Error in _processPartialApprovalItem', e, s);
      throw Exception('Failed to process partial approval item');
    }
  }

  // this function is created and will create variant and stock and update transactionitem and return
  // new variant so that it could be updated.
  Future<Variant> _handleVariantAndStockInternal({
    required TransactionItem item,
    required InventoryRequest request,
    required Variant variant,
    required int approvedQuantity,
  }) async {
    variant.isShared = true;
    await _capella.updateVariant(updatables: [variant]);

    // The destination branch's POS catalog filters variants by a tax-code set
    // derived from ITS VAT setting. A transferred variant that keeps the source
    // branch's code is invisible (and mis-taxed) when the branches' VAT regimes
    // differ, so resolve the destination VAT status and re-code accordingly.
    // Local-first to stay off the network for the operator's own branch.
    var destEbm = await ProxyService.strategy.ebm(
      branchId: request.subBranchId!,
      fetchRemote: false,
    );
    destEbm ??= await ProxyService.strategy.ebm(
      branchId: request.subBranchId!,
      fetchRemote: true,
    );
    final bool destVatEnabled = destEbm?.vatEnabled ?? false;

    // Check if this variant has already been ordered by this branch
    VariantBranch? existingVariantBranch = await _capella.variantBranch(
      variantId: variant.id,
      destinationBranchId: request.subBranchId!,
    );

    if (existingVariantBranch != null) {
      // Variant already exists for this branch, use the existing one
      final existingVariant = await _capella.getVariant(
        id: existingVariantBranch.newVariantId,
      );
      if (existingVariant != null) {
        prepareDestinationVariantForPosCatalog(existingVariant);

        // Heal tax coding for the destination VAT regime — variants created by
        // an earlier transfer (before this fix) may carry the source branch's
        // code, keeping them hidden on the destination until re-transferred.
        final healCode = destinationTaxTyCd(
          sourceTaxTyCd: existingVariant.taxTyCd,
          destVatEnabled: destVatEnabled,
        );
        if (existingVariant.taxTyCd != healCode) {
          existingVariant.taxTyCd = healCode;
          existingVariant.taxName = healCode;
          existingVariant.taxPercentage = destinationTaxPercentage(
            taxTyCd: healCode,
            fallback: existingVariant.taxPercentage,
          );
        }
        // Increment destination on-hand from Ditto truth (variant.stock / qty
        // placeholders must not be used — they caused repeat transfers to reset
        // or skip qty when stockId was missing on the variant document).
        final stock = await applyDestinationStockDelta(
          destVariant: existingVariant,
          destinationBranchId: request.subBranchId!,
          approvedQuantity: approvedQuantity,
        );
        existingVariant.stock = stock;
        existingVariant.stockId = stock.id;
        // Persist tax/import/purchase heals + stockId link for POS catalog.
        await _capella.updateVariant(updatables: [existingVariant]);
        talker.info(
          'Branch transfer CREATE(existing): destVariant=${existingVariant.id} '
          'name="${existingVariant.name}" branchId=${existingVariant.branchId} '
          'taxTyCd=${existingVariant.taxTyCd} '
          'stockId=${existingVariant.stockId} '
          'destBranchId=${request.subBranchId} destVatEnabled=$destVatEnabled '
          'stock.currentStock=${existingVariant.stock?.currentStock}',
        );
        return existingVariant;
      }
    }

    // Create a new variant for this branch
    final String newVariantId = const Uuid().v4();
    final String newModrId = const Uuid().v4().substring(0, 5);

    // Re-code the new destination variant for the destination VAT regime so it
    // passes that branch's POS catalog taxTyCd filter (and taxes correctly).
    final destTaxTyCd = destinationTaxTyCd(
      sourceTaxTyCd: variant.taxTyCd,
      destVatEnabled: destVatEnabled,
    );
    final now = DateTime.now().toUtc();
    final newVariant = variant.copyWith(
      id: newVariantId,
      modrId: newModrId,
      isShared: true,
      branchId: request.subBranchId!,
      taxTyCd: destTaxTyCd,
      taxName: destTaxTyCd,
      taxPercentage: destinationTaxPercentage(
        taxTyCd: destTaxTyCd,
        fallback: variant.taxPercentage,
      ),
      lastTouched: now,
    );
    prepareDestinationVariantForPosCatalog(newVariant);
    // copyWith carried the SOURCE branch's stock/stockId over; without this the
    // destination variant shares the source's stock document (and its
    // currentStockMilli COUNTER), so the transfer adds to and deducts from the
    // same on-hand.
    detachInheritedStockLink(newVariant);

    final createdVariant = await _capella.create<Variant>(data: newVariant);
    if (createdVariant == null) {
      throw Exception('Failed to create new variant');
    }

    // Create stock for the new variant
    final stock = await _createNewStockForSharedVariant(
      variant: createdVariant,
      destinationBranchId: request.subBranchId!,
      approvedQuantity: approvedQuantity,
    );

    // Update the variant with the new stock
    createdVariant.stock = stock;
    createdVariant.stockId = stock.id;
    await _capella.updateVariant(updatables: [createdVariant]);

    // Create the variant branch mapping
    Branch? sourceBranch = await _capella.branch(
      serverId: request.mainBranchId!,
    );
    if (sourceBranch == null) {
      throw Exception('Source branch not found');
    }

    final variantBranch = VariantBranch(
      variantId: variant.id,
      newVariantId: newVariantId,
      sourceBranchId: sourceBranch.id,
      // The lookup above uses subBranchId; request.branch can be the sender.
      destinationBranchId: request.subBranchId!,
    );

    await _capella.create<VariantBranch>(data: variantBranch);

    talker.info(
      'Branch transfer CREATE(new): destVariant=${createdVariant.id} '
      'name="${createdVariant.name}" branchId=${createdVariant.branchId} '
      'taxTyCd=${createdVariant.taxTyCd} stockId=${createdVariant.stockId} '
      'destBranchId=${request.subBranchId} destVatEnabled=$destVatEnabled '
      'stock.branchId=${stock.branchId} stock.currentStock=${stock.currentStock}',
    );

    return createdVariant;
  }

  Future<void> _updateMainBranchStock({
    required String variantId,
    required int approvedQuantity,
    required bool isDeducting,
    Variant? variant,
  }) async {
    try {
      final Variant? v = variant ?? await _capella.getVariant(id: variantId);

      if (v?.stock == null || v!.stock!.branchId.trim().isEmpty) {
        talker.error('Stock not found for variant: $variantId');
        throw Exception('Stock not found');
      }

      final String stockId = v.stock!.id;
      final double delta = isDeducting
          ? -approvedQuantity.toDouble()
          : approvedQuantity.toDouble();

      // Atomic currentStockMilli COUNTER increment. The previous absolute
      // `currentStock - approvedQuantity` write was computed from the variant
      // resolved at the start of the approval, so a sale rung up on another till
      // in between was silently restored (register-wins reconciliation in
      // sync/utils/stock_qty_milli.dart then pushed it into the COUNTER too).
      await _capella.updateStock(
        stockId: stockId,
        currentStock: delta,
        appending: true,
        lastTouched: DateTime.now().toUtc(),
        ebmSynced: false,
      );

      // `value` is derived from the post-move qty, so read the merged counter
      // back instead of trusting the pre-move snapshot. Metadata-only update:
      // it does not touch currentStock / rsdQty.
      final after = await _capella.getStockById(id: stockId);
      final double updatedStock =
          after?.currentStock ?? ((v.stock!.currentStock ?? 0) + delta);
      final double unitPrice = (v.retailPrice ?? v.supplyPrice ?? 0).toDouble();
      await _capella.updateStock(
        stockId: stockId,
        value: updatedStock * unitPrice,
      );
    } catch (e, s) {
      talker.error('Error updating main branch stock', e, s);
      throw Exception('Failed to update main branch stock');
    }
  }

  void _showSnackBar({
    required String message,
    required BuildContext context,
    bool isError = false,
  }) {
    if (context.mounted) {
      if (isError) {
        showErrorNotification(context, message);
      } else {
        showSuccessNotification(context, message);
      }
    }
  }
}

class _ItemApprovalResult {
  const _ItemApprovalResult({required this.ok, this.line});

  final bool ok;
  final BranchTransferApprovedLine? line;
}

class _PartialApprovalResult {
  const _PartialApprovalResult({required this.ok, this.lines = const []});

  final bool ok;
  final List<BranchTransferApprovedLine> lines;
}

/// Statuses a sender may still approve. Anything else (approved, rejected,
/// voided, fulfilled) was handled already, maybe on another device.
bool isApprovableRequestStatus(String? status) =>
    status == null ||
    status == RequestStatus.pending ||
    status == RequestStatus.processing ||
    status == RequestStatus.partiallyApproved;

/// Units still to approve on a line: never negative.
int remainingToApprove({required int requested, required int approved}) {
  final left = requested - approved;
  return left < 0 ? 0 : left;
}

/// What a bulk approval of one request came to.
class ApprovalReport {
  /// Some lines were short of stock and left for a person to decide.
  bool needsAttention = false;
}
