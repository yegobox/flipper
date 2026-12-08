import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

/// Supabase addons row mapped in Dart (non-Brick; server table `addons`).
class PlanAddon {
  final String id;
  final String? planId;
  final String? addonName;
  final DateTime? createdAt;

  PlanAddon({String? id, this.planId, this.addonName, this.createdAt})
    : id = id ?? const Uuid().v4();

  /// Build from a Supabase `addons` row (`snake_case` keys).
  factory PlanAddon.fromSupabaseJson(Map<String, dynamic> row) => PlanAddon(
    id: row['id']?.toString(),
    planId: row['plan_id']?.toString(),
    addonName: row['addon_name']?.toString(),
    createdAt: row['created_at'] == null
        ? null
        : DateTime.tryParse(row['created_at'].toString()),
  );

  factory PlanAddon.fromDittoDocument(Map<String, dynamic> doc) {
    DateTime? parse(dynamic v) =>
        v == null ? null : DateTime.tryParse(v.toString());

    final rawId = doc['_id'] ?? doc['id'];
    return PlanAddon(
      id: rawId?.toString() ?? const Uuid().v4(),
      planId: doc['planId']?.toString(),
      addonName: doc['addonName']?.toString(),
      createdAt: parse(doc['createdAt']),
    );
  }
}

/// Subscription plan: Supabase is the source of truth for writes (`Supabase.instance.client`,
/// see [CoreSync]). Offline reads use Ditto (`PlanDittoScheduler` / [PlanDittoSyncService]
/// push from backend).
class Plan {
  final String? id;
  String? businessId;
  String? branchId;
  String? selectedPlan;
  String? planTemplateId;
  int? additionalDevices;
  bool? isYearlyPlan;
  int? totalPrice;
  DateTime? createdAt;
  bool? paymentCompletedByUser;

  String? rule;
  String? paymentMethod;

  final List<PlanAddon>? addons;

  DateTime? nextBillingDate;

  int? numberOfPayments;

  String? phoneNumber;
  String? externalId;

  String? paymentStatus;
  DateTime? lastProcessedAt;
  String? lastError;
  DateTime? updatedAt;
  DateTime? lastUpdated;
  String? processingStatus;

  /// Set when payment succeeds (mirrors `last_payment_date` in Supabase / Ditto).
  DateTime? lastPaymentDate;

  /// Whole months between `last_payment_date` and `paid_through_date`.
  ///
  /// Informational and read-only: Supabase generates the column, so writers
  /// must never send it (Postgres rejects writes to generated columns).
  /// Billing ignores it.
  final int? monthsCovered;

  /// The monthly price staff agreed with the customer, in RWF (`price_per_month`).
  ///
  /// Informational only; billing ignores it. Null when nobody typed one.
  final int? pricePerMonth;

  Plan({
    String? id,
    this.businessId,
    this.branchId,
    this.selectedPlan,
    this.planTemplateId,
    this.additionalDevices,
    this.isYearlyPlan,
    this.totalPrice,
    this.createdAt,
    this.paymentCompletedByUser = false,
    this.rule,
    this.paymentMethod,
    this.nextBillingDate,
    this.numberOfPayments,
    this.addons = const [],
    this.phoneNumber,
    this.externalId,
    this.paymentStatus,
    this.lastProcessedAt,
    this.lastError,
    this.updatedAt,
    this.lastUpdated,
    this.processingStatus,
    this.lastPaymentDate,
    this.monthsCovered,
    this.pricePerMonth,
  }) : id = id ?? const Uuid().v4();

  /// The business's `plans` row with its `addons`, as the Ditto read gives
  /// them, or null when it has none. Every Supabase plan read goes through
  /// here: a plan read without its add-ons is saved back without them.
  static Future<Plan?> fetchFromSupabase(
    String businessId, {
    SupabaseClient? client,
  }) async {
    final row = await (client ?? Supabase.instance.client)
        .from('plans')
        .select('*, addons(*)')
        .eq('business_id', businessId)
        .maybeSingle();
    if (row == null) return null;
    return Plan.fromSupabaseJson(Map<String, dynamic>.from(row));
  }

  /// Live `plans` rows for [businessId]. Realtime rows carry no `addons`
  /// embed: read each one with [Plan.fromStreamRow].
  static Stream<List<Map<String, dynamic>>> watchSupabaseRows(
    String businessId, {
    SupabaseClient? client,
  }) =>
      _rowsOverride?.call(businessId) ??
      (client ?? Supabase.instance.client)
          .from('plans')
          .stream(primaryKey: ['id'])
          .eq('business_id', businessId);

  static Stream<List<Map<String, dynamic>>> Function(String businessId)?
  _rowsOverride;

  /// Test seam: [watchSupabaseRows] answers from [rows] instead of Supabase.
  @visibleForTesting
  static void setRowsStreamOverride(
    Stream<List<Map<String, dynamic>>> Function(String businessId)? rows,
  ) => _rowsOverride = rows;

  /// A realtime `plans` row as a plan. Realtime has no embeds, so a row
  /// without `addons` keeps [previous]'s add-ons when it is the same plan:
  /// reading "no add-ons" there would make a Business+HR plan look switched
  /// and be repriced. A row that carries `addons` replaces them.
  factory Plan.fromStreamRow(Map<String, dynamic> row, {Plan? previous}) {
    final samePlan = previous != null && previous.id == row['id']?.toString();
    if (row.containsKey('addons') || !samePlan) {
      return Plan.fromSupabaseJson(row);
    }
    return Plan.fromSupabaseJson({
      ...row,
      'addons': [
        for (final addon in previous.addons ?? const <PlanAddon>[])
          {
            'id': addon.id,
            'plan_id': addon.planId,
            'addon_name': addon.addonName,
            'created_at': addon.createdAt?.toIso8601String(),
          },
      ],
    });
  }

  /// Build from a Supabase PostgREST row (`snake_case` keys). An embedded
  /// `addons(*)` list becomes [addons].
  factory Plan.fromSupabaseJson(Map<String, dynamic> row) {
    DateTime? parse(dynamic v) =>
        v == null ? null : DateTime.tryParse(v.toString());

    return Plan(
      id: row['id']?.toString(),
      businessId: row['business_id']?.toString(),
      branchId: row['branch_id']?.toString(),
      selectedPlan: row['selected_plan']?.toString(),
      planTemplateId: row['plan_template_id']?.toString(),
      additionalDevices: (row['additional_devices'] as num?)?.toInt(),
      isYearlyPlan: row['is_yearly_plan'] as bool?,
      totalPrice: (row['total_price'] as num?)?.toInt(),
      createdAt: parse(row['created_at']),
      paymentCompletedByUser:
          row['payment_completed_by_user'] as bool? ?? false,
      rule: row['rule']?.toString(),
      paymentMethod: row['payment_method']?.toString(),
      nextBillingDate: parse(row['next_billing_date']),
      numberOfPayments: (row['number_of_payments'] as num?)?.toInt(),
      phoneNumber: row['phone_number']?.toString(),
      externalId: row['external_id']?.toString(),
      paymentStatus: row['payment_status']?.toString(),
      lastProcessedAt: parse(row['last_processed_at']),
      lastError: row['last_error']?.toString(),
      updatedAt: parse(row['updated_at']),
      lastUpdated: parse(row['last_updated']),
      processingStatus: row['processing_status']?.toString(),
      lastPaymentDate: parse(row['last_payment_date']),
      monthsCovered: (row['months_covered'] as num?)?.toInt(),
      pricePerMonth: (row['price_per_month'] as num?)?.toInt(),
      addons: [
        for (final addon in row['addons'] as List<dynamic>? ?? const [])
          PlanAddon.fromSupabaseJson(Map<String, dynamic>.from(addon as Map)),
      ],
    );
  }
}
