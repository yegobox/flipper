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

  /// Paper came out. "completed" alone only means signed in older versions.
  static bool isPrinted(TransactionDelegation job) =>
      job.status == 'print_done' || job.step == DelegationStep.printed.name;

  /// What was sold, as the sender sent it: "2 × Milk, 1 × Bread, +3".
  static String itemsOf(TransactionDelegation job) {
    final sent = job.additionalData?['itemSnapshots'];
    if (sent is! List) return '';
    final items = [
      for (final item in sent)
        if (item is Map && item['name'] != null)
          '${_quantity.format(num.tryParse('${item['qty']}') ?? 1)} × '
              '${item['name']}',
    ];
    return [
      ...items.take(3),
      if (items.length > 3) '+${items.length - 3}',
    ].join(', ');
  }

  static final _quantity = NumberFormat('#,##0.###', 'en_US');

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
