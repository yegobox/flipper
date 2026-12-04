import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/sync/utils/stock_transfer_state.dart';

/// Reads a `stock_requests` Ditto document, embedded lines included.
InventoryRequest inventoryRequestFromDitto(Map<String, dynamic> data) {
  // Parse transactionItems from embedded data
  List<TransactionItem>? items;
  if (data['transactionItems'] != null) {
    if (data['transactionItems'] is List) {
      talker.info(
        'Parsing ${data['transactionItems'].length} embedded items for Request ${data['_id']}',
      );
      try {
        items = (data['transactionItems'] as List).map((itemData) {
          final itemMap = Map<String, dynamic>.from(itemData);
          return TransactionItem(
            id: itemMap['id'],
            name: itemMap['name'],
            qty: (itemMap['qty'] as num?)?.toDouble() ?? 0.0,
            price: (itemMap['price'] as num?)?.toDouble() ?? 0.0,
            discount: (itemMap['discount'] as num?)?.toDouble() ?? 0.0,
            prc: (itemMap['prc'] as num?)?.toDouble() ?? 0.0,
            ttCatCd: itemMap['ttCatCd'],
            quantityRequested:
                (itemMap['quantityRequested'] as num?)?.toInt() ?? 0,
            quantityApproved:
                (itemMap['quantityApproved'] as num?)?.toInt() ?? 0,
            quantityShipped: (itemMap['quantityShipped'] as num?)?.toInt() ?? 0,
            transactionId: itemMap['transactionId'],
            variantId: itemMap['variantId'],
            inventoryRequestId: itemMap['inventoryRequestId'],
          );
        }).toList();
      } catch (e) {
        talker.error('Error parsing embedded items: $e');
      }
    } else {
      talker.error(
        'transactionItems is not a List: ${data['transactionItems'].runtimeType}',
      );
    }
  } else {
    talker.warning('No transactionItems found in request ${data['_id']}');
  }

  return InventoryRequest(
    id: data['_id'] ?? data['id'],
    mainBranchId: data['mainBranchId'],
    subBranchId: data['subBranchId'],
    mainBranchName: data['mainBranchName'],
    subBranchName: data['subBranchName'],
    branchId: data['branchId'],
    createdAt: data['createdAt'] != null
        ? DateTime.tryParse(data['createdAt'])
        : null,
    status: data['status'],
    deliveryDate: data['deliveryDate'] != null
        ? DateTime.tryParse(data['deliveryDate'])
        : null,
    deliveryNote: data['deliveryNote'],
    orderNote: data['orderNote'],
    customerReceivedOrder: data['customerReceivedOrder'],
    driverRequestDeliveryConfirmation:
        data['driverRequestDeliveryConfirmation'],
    driverId: data['driverId'],
    updatedAt: data['updatedAt'] != null
        ? DateTime.tryParse(data['updatedAt'])
        : null,
    itemCounts: data['itemCounts'],
    bhfId: data['bhfId'],
    tinNumber: data['tinNumber'],
    financingId: data['financingId'],
    transactionItems: items,
    approvedBy: data['approvedBy'],
    approvedAt: data['approvedAt'] != null
        ? DateTime.tryParse(data['approvedAt'])
        : null,
  )..readTransferFields(data);
}
