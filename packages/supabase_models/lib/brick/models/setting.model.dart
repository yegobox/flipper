import 'package:brick_offline_first_with_supabase/brick_offline_first_with_supabase.dart';
import 'package:brick_sqlite/brick_sqlite.dart';
import 'package:brick_supabase/brick_supabase.dart';
import 'package:uuid/uuid.dart';

@ConnectOfflineFirstWithSupabase(
  supabaseConfig: SupabaseSerializable(tableName: 'settings'),
)
class Setting extends OfflineFirstWithSupabaseModel {
  @Supabase(unique: true)
  @Sqlite(index: true, unique: true)
  final String id;

  String? email;

  String? userId;
  bool? openReceiptFileOSaleComplete;
  bool? autoPrint;
  bool? sendDailyReport;
  String? defaultLanguage;
  bool? attendnaceDocCreated;
  bool? isAttendanceEnabled;
  String? type;
  bool? enrolledInBot;
  String? deviceToken;
  String? businessPhoneNumber;
  bool? autoRespond;
  String? token;
  bool? hasPin = false;
  String? adminPin;
  bool? isAdminPinEnabled;
  String? businessId;
  String? createdAt;
  bool? enablePriceQuantityAdjustment;
  bool? isCurrencyDecimal;

  /// When true, checkout may exceed on-hand qty (local stock floors at 0);
  /// RRA stock IO/master are capped to units that were available at sale start.
  bool? allowSellingBelowStock;

  /// Ticket Review + Handover workflow (opt-in, default off). When enabled, a
  /// fully-paid ticket is held at `pendingReview`/`awaitingHandover` until a
  /// Reviewer confirms the payment and a Stock Manager records handover,
  /// instead of completing immediately.
  bool? enableTicketReviewWorkflow;

  /// Item exchange (opt-in, default off). When enabled, a completed sale shows
  /// "Exchange item": the customer brings items back and takes others, and the
  /// price difference is paid or given back. The original sale is never edited.
  /// Lives in Ditto `settings` (read by `getSetting`); not pushed to Supabase.
  @Supabase(ignore: true)
  bool? enableSaleExchange;

  /// Ordering lists only this business's own branches (null means on). Off also
  /// finds branches of other businesses on Flipper. Lives in Ditto `settings`
  /// only: not pushed to Supabase and not a SQLite column.
  @Supabase(ignore: true)
  @Sqlite(ignore: true)
  bool? showOnlyOwnBranches;

  DateTime? lastTouched;

  DateTime? deletedAt;
  Setting({
    String? id,
    this.email,
    this.userId,
    this.openReceiptFileOSaleComplete,
    this.autoPrint,
    this.sendDailyReport,
    this.defaultLanguage,
    this.attendnaceDocCreated,
    this.isAttendanceEnabled,
    this.type,
    this.enrolledInBot,
    this.deviceToken,
    this.businessPhoneNumber,
    this.autoRespond,
    this.token,
    this.hasPin,
    this.adminPin,
    this.isAdminPinEnabled,
    this.businessId,
    this.createdAt,
    this.enablePriceQuantityAdjustment,
    this.isCurrencyDecimal,
    this.allowSellingBelowStock,
    this.enableTicketReviewWorkflow,
    this.enableSaleExchange,
    this.showOnlyOwnBranches,
    this.lastTouched,
    this.deletedAt,
  }) : id = id ?? const Uuid().v4();

  factory Setting.fromJson(Map<String, dynamic> json) {
    return Setting(
      id: (json['_id'] ?? json['id']) as String?,
      email: json['email'] as String?,
      userId: json['userId'] as String?,
      openReceiptFileOSaleComplete:
          json['openReceiptFileOSaleComplete'] as bool?,
      autoPrint: json['autoPrint'] as bool?,
      sendDailyReport: json['sendDailyReport'] as bool?,
      defaultLanguage: json['defaultLanguage'] as String?,
      attendnaceDocCreated: json['attendnaceDocCreated'] as bool?,
      isAttendanceEnabled: json['isAttendanceEnabled'] as bool?,
      type: json['type'] as String?,
      enrolledInBot: json['enrolledInBot'] as bool?,
      deviceToken: json['deviceToken'] as String?,
      businessPhoneNumber: json['businessPhoneNumber'] as String?,
      autoRespond: json['autoRespond'] as bool?,
      token: json['token'] as String?,
      hasPin: json['hasPin'] as bool?,
      adminPin: json['adminPin'] as String?,
      isAdminPinEnabled: json['isAdminPinEnabled'] as bool?,
      businessId: json['businessId'] as String?,
      createdAt: json['createdAt'] as String?,
      enablePriceQuantityAdjustment:
          json['enablePriceQuantityAdjustment'] as bool?,
      isCurrencyDecimal: json['isCurrencyDecimal'] as bool?,
      allowSellingBelowStock: json['allowSellingBelowStock'] as bool? ??
          json['allow_selling_below_stock'] as bool?,
      enableTicketReviewWorkflow: json['enableTicketReviewWorkflow'] as bool?,
      enableSaleExchange: json['enableSaleExchange'] as bool?,
      showOnlyOwnBranches: json['showOnlyOwnBranches'] as bool?,
      lastTouched: json['lastTouched'] != null
          ? DateTime.tryParse(json['lastTouched'] as String)
          : null,
      deletedAt: json['deletedAt'] != null
          ? DateTime.tryParse(json['deletedAt'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      '_id': id,
      'id': id,
      'email': email,
      'userId': userId,
      'openReceiptFileOSaleComplete': openReceiptFileOSaleComplete,
      'autoPrint': autoPrint,
      'sendDailyReport': sendDailyReport,
      'defaultLanguage': defaultLanguage,
      'attendnaceDocCreated': attendnaceDocCreated,
      'isAttendanceEnabled': isAttendanceEnabled,
      'type': type,
      'enrolledInBot': enrolledInBot,
      'deviceToken': deviceToken,
      'businessPhoneNumber': businessPhoneNumber,
      'autoRespond': autoRespond,
      'token': token,
      'hasPin': hasPin,
      'adminPin': adminPin,
      'isAdminPinEnabled': isAdminPinEnabled,
      'businessId': businessId,
      'createdAt': createdAt,
      'enablePriceQuantityAdjustment': enablePriceQuantityAdjustment,
      'isCurrencyDecimal': isCurrencyDecimal,
      'allowSellingBelowStock': allowSellingBelowStock,
      'enableTicketReviewWorkflow': enableTicketReviewWorkflow,
      'enableSaleExchange': enableSaleExchange,
      'showOnlyOwnBranches': showOnlyOwnBranches,
      'lastTouched': lastTouched?.toIso8601String(),
      'deletedAt': deletedAt?.toIso8601String(),
    };
  }
}
