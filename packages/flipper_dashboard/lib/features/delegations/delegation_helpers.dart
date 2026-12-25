import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

abstract final class DelegationHelpers {
  static String formatWhen(DateTime dateTime) =>
      DateFormat('MMM dd, yyyy · HH:mm').format(dateTime.toLocal());

  static String formatAmount(double amount) {
    final formatted = NumberFormat('#,##0.00', 'en_US').format(amount);
    return 'RWF $formatted';
  }

  static String statusLabel(String status) => switch (status) {
    'completed' => FlipperL10n.current.delegationStatusCompleted,
    'delegated' => FlipperL10n.current.delegationStatusDelegated,
    'failed' => FlipperL10n.current.delegationStatusFailed,
    _ => status,
  };

  static IconData statusIcon(String status) => switch (status) {
    'completed' => Icons.check_rounded,
    'delegated' => Icons.arrow_forward_rounded,
    'failed' => Icons.close_rounded,
    _ => Icons.info_outline_rounded,
  };

  /// Tint behind a status icon or badge. Amber is only for "not done yet".
  static Color statusTint(String status) => switch (status) {
    'completed' => PosTokens.gain.withValues(alpha: 0.12),
    'delegated' => PosTokens.warnTint,
    'failed' => PosTokens.lossTint,
    _ => PosTokens.surface2,
  };

  static Color statusColor(String status) => switch (status) {
    'completed' => PosTokens.gainInk,
    'delegated' => PosTokens.warnInk,
    'failed' => PosTokens.lossInk,
    _ => PosTokens.ink2,
  };

  static String displayName(String? customerName, String transactionId) {
    if (customerName != null && customerName.trim().isNotEmpty) {
      return customerName.trim();
    }
    if (transactionId.length > 8) {
      return FlipperL10n.current.delegationTransactionName(
        transactionId.substring(0, 8),
      );
    }
    return FlipperL10n.current.delegationTransactionName(transactionId);
  }
}
