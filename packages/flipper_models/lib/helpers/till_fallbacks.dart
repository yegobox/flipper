import 'package:flipper_services/proxy.dart';
import 'package:supabase_models/brick/repository/sent_job_zone.dart';

/// What signing and printing a receipt take from the till when the sale does
/// not say: the customer being served, the tender picked, the refund reason.
///
/// Normally that is this till's own box. While it fulfils a receipt another
/// till sent, its box describes a *different* customer, so the job runs in
/// [runForJob] with the sending till's values and never reads this one's.
class TillFallbacks {
  const TillFallbacks({
    this.customerName,
    this.customerPhone,
    this.customerTin,
    this.purchaseCode,
    this.refundReason,
    this.paymentTypeCode,
  });

  factory TillFallbacks.fromJson(Map<dynamic, dynamic> json) => TillFallbacks(
    customerName: json['customerName'] as String?,
    customerPhone: json['customerPhone'] as String?,
    customerTin: json['customerTin'] as String?,
    purchaseCode: json['purchaseCode'] as String?,
    refundReason: json['refundReason'] as String?,
    paymentTypeCode: json['paymentTypeCode'] as String?,
  );

  final String? customerName;
  final String? customerPhone;
  final String? customerTin;
  final String? purchaseCode;
  final String? refundReason;

  /// RRA's `pmtTyCd`: `01` cash … `06` MoMo.
  final String? paymentTypeCode;

  Map<String, dynamic> toJson() => {
    'customerName': customerName,
    'customerPhone': customerPhone,
    'customerTin': customerTin,
    'purchaseCode': purchaseCode,
    'refundReason': refundReason,
    'paymentTypeCode': paymentTypeCode,
  };

  static TillFallbacks? get _job => SentJobZone.current?.till as TillFallbacks?;

  /// The running job's values, else this till's.
  static TillFallbacks get current => _job ?? const _ThisTill();

  /// Whether this code runs for a receipt another till sent.
  static bool get isForAnotherTill => _job != null;

  /// Runs [body], and everything it starts, for the till that sent the job and
  /// on its branch.
  static Future<T> runForJob<T>(
    TillFallbacks sender,
    Future<T> Function() body, {
    String? branchId,
    String? businessId,
  }) => SentJobZone(
    branchId: branchId,
    businessId: businessId,
    till: sender,
  ).run(body);
}

/// This till's own values, read when asked for.
class _ThisTill extends TillFallbacks {
  const _ThisTill();

  @override
  String? get customerName => ProxyService.box.customerName();
  @override
  String? get customerPhone =>
      ProxyService.box.currentSaleCustomerPhoneNumber();
  @override
  String? get customerTin => ProxyService.box.customerTin();
  @override
  String? get purchaseCode => ProxyService.box.purchaseCode();
  @override
  String? get refundReason => ProxyService.box.getRefundReason();
  @override
  String? get paymentTypeCode => ProxyService.box.pmtTyCd();
}
