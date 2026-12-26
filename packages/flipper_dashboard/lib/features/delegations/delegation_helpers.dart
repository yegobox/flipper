import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_models/brick/models/transaction_delegation.model.dart';

abstract final class DelegationHelpers {
  /// The status people care about: whether there is paper. Older versions read
  /// "completed" as signed, so one that did not print says that too.
  static String statusOf(TransactionDelegation job) => switch (job.status) {
    'delegated' || 'print_queued' || 'print_working' => 'delegated',
    'failed' || 'print_failed' => 'failed',
    _ when job.step == DelegationStep.printFailed.name => 'failed',
    'print_done' => 'completed',
    'processing' => 'delegated',
    final other => other,
  };

  static String formatWhen(DateTime dateTime) =>
      DateFormat('MMM dd, yyyy · HH:mm').format(dateTime.toLocal());

  static String formatAmount(double amount) {
    final formatted = NumberFormat('#,##0.00', 'en_US').format(amount);
    return 'RWF $formatted';
  }

  static String statusLabel(String status) => switch (status) {
    'completed' ||
    'print_done' => FlipperL10n.current.delegationStatusCompleted,
    'delegated' ||
    'print_queued' ||
    'print_working' => FlipperL10n.current.delegationStatusDelegated,
    'failed' || 'print_failed' => FlipperL10n.current.delegationStatusFailed,
    _ => status,
  };

  static IconData statusIcon(String status) => switch (status) {
    'completed' || 'print_done' => Icons.check_rounded,
    'delegated' ||
    'print_queued' ||
    'print_working' => Icons.arrow_forward_rounded,
    'failed' || 'print_failed' => Icons.close_rounded,
    _ => Icons.info_outline_rounded,
  };

  /// Tint behind a status icon or badge. Amber is only for "not done yet".
  static Color statusTint(String status) => switch (status) {
    'completed' || 'print_done' => PosTokens.gainTint,
    'delegated' || 'print_queued' || 'print_working' => PosTokens.warnTint,
    'failed' || 'print_failed' => PosTokens.lossTint,
    _ => PosTokens.surface2,
  };

  static Color statusColor(String status) => switch (status) {
    'completed' || 'print_done' => PosTokens.gainInk,
    'delegated' || 'print_queued' || 'print_working' => PosTokens.warnInk,
    'failed' || 'print_failed' => PosTokens.lossInk,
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
