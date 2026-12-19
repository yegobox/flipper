import 'package:brick_offline_first_with_supabase/brick_offline_first_with_supabase.dart';
import 'package:brick_sqlite/brick_sqlite.dart';
import 'package:brick_supabase/brick_supabase.dart';
import 'package:uuid/uuid.dart';

/// WhatsApp delivery backend stored on [BranchSmsConfig.whatsappProvider].
///
/// Meta Cloud API (`2`) is the only backend. OpenWA (`1`) is retired: old rows
/// were moved to Meta, and data-connector sends `openwa` requests via Meta.
abstract final class WhatsAppChannel {
  static const int meta = 2;

  /// API string for data-connector. Always `meta`, whatever [code] a row
  /// still holds.
  static String toApiProvider(int? code) => 'meta';
}

@ConnectOfflineFirstWithSupabase(
  supabaseConfig: SupabaseSerializable(tableName: 'branch_sms_configs'),
)
class BranchSmsConfig extends OfflineFirstWithSupabaseModel {
  @Supabase(unique: true)
  @Sqlite(index: true, unique: true)
  final String id;

  final String branchId;
  String? smsPhoneNumber;
  bool enableSms;
  bool enableWhatsapp;

  /// `2` = Meta Cloud API (see [WhatsAppChannel]).
  int whatsappProvider;

  BranchSmsConfig({
    String? id,
    required this.branchId,
    this.smsPhoneNumber,
    this.enableSms = false,
    this.enableWhatsapp = false,
    this.whatsappProvider = WhatsAppChannel.meta,
  }) : id = id ?? const Uuid().v4();

  /// Derived, never stored. Without these annotations Brick generates a
  /// persisted `has_any_channel_enabled` column for it, which can then go
  /// stale relative to the two flags it is computed from.
  @Sqlite(ignore: true)
  @Supabase(ignore: true)
  bool get hasAnyChannelEnabled => enableSms || enableWhatsapp;
}
