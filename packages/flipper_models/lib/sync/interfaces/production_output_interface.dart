import 'dart:async';

import 'package:supabase_models/brick/models/work_order_material.dart';

/// Interface for production output operations (SAP-inspired Work Order concept)
///
/// This interface defines methods for managing work orders (production plans)
/// and recording actual production output, following patterns from ProductInterface.
abstract class ProductionOutputInterface {
  /// Get work orders for a branch within a date range
  Future<List<dynamic>> getWorkOrders({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    String? status,
  });

  /// Create a new work order. [materials] are the raw materials it uses.
  Future<dynamic> createWorkOrder({
    required String branchId,
    required String businessId,
    required String variantId,
    String? variantName,
    required double plannedQuantity,
    required DateTime targetDate,
    String? shiftId,
    String? notes,
    List<WorkOrderMaterial> materials = const [],
  });

  /// Update an existing work order. With [fromStatus] set, the update
  /// applies only while the order still has that status, so a stale copy on
  /// one till can't undo what another till already did.
  Future<void> updateWorkOrder({
    required String workOrderId,
    double? plannedQuantity,
    String? status,
    String? notes,
    String? fromStatus,
  });

  /// Delete a work order
  Future<void> deleteWorkOrder({required String workOrderId});

  /// Get actual output records for a branch
  Future<List<dynamic>> getActualOutputs({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
    String? workOrderId,
  });

  /// Record actual production output
  Future<dynamic> recordActualOutput({
    required String workOrderId,
    required String branchId,
    required double actualQuantity,
    required String userId,
    String? varianceReason,
    String? notes,
  });

  /// Update an actual output record
  Future<void> updateActualOutput({
    required String outputId,
    double? actualQuantity,
    String? varianceReason,
    String? notes,
  });

  /// Stream of work orders for real-time updates
  Stream<List<dynamic>> workOrdersStream({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
  });

  /// Stream of actual output records for real-time updates.
  ///
  /// The work-order stream already carries the rolled-up `actualQuantity`, so
  /// this exists for anything that needs the individual records — notably the
  /// variance-by-reason breakdown on the production dashboard.
  Stream<List<dynamic>> actualOutputsStream({
    required String branchId,
    DateTime? startDate,
    DateTime? endDate,
  });

  /// Get variance summary for a period
  Future<Map<String, dynamic>> getVarianceSummary({
    required String branchId,
    required DateTime startDate,
    required DateTime endDate,
  });
}
