import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/features/incoming_orders/om_tokens.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/request_branch_names.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/branch_by_id_provider.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// From/To flow strip. Incoming: requester → active branch.
/// Outgoing: active branch (requester) → main/fulfiller branch.
class BranchInfo extends ConsumerWidget {
  final InventoryRequest request;
  final Branch activeBranch;
  final bool isIncoming;

  /// Drops the strip's own card (fill, border, radius) when it sits inside a
  /// panel that already frames it, like the desktop request detail.
  final bool embedded;

  const BranchInfo({
    Key? key,
    required this.request,
    required this.activeBranch,
    this.isIncoming = true,
    this.embedded = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unknown = context.flipperL10n.incomingOrdersUnknown;
    if (isIncoming) {
      final lookup = request.subBranchId == null
          ? null
          : ref.watch(branchByIdProvider(branchId: request.subBranchId));
      return _FlowStrip(
        fromName:
            requesterBranchName(request, lookedUp: lookup?.value?.name) ??
            _pendingOr(lookup, unknown),
        toName: activeBranch.name ?? unknown,
        embedded: embedded,
      );
    }

    // Outgoing: this store is requester (sub); destination is mainBranch.
    final lookup = request.mainBranchId == null
        ? null
        : ref.watch(branchByIdProvider(branchId: request.mainBranchId));
    return _FlowStrip(
      fromName: activeBranch.name ?? request.branch?.name ?? unknown,
      toName:
          supplierBranchName(request, lookedUp: lookup?.value?.name) ??
          _pendingOr(lookup, unknown),
      embedded: embedded,
    );
  }

  /// '…' only while the lookup is still running; Unknown once it has failed
  /// or found nothing.
  static String _pendingOr(AsyncValue<Branch?>? lookup, String unknown) =>
      lookup != null && lookup.isLoading ? '…' : unknown;
}

class _FlowStrip extends StatelessWidget {
  const _FlowStrip({
    required this.fromName,
    required this.toName,
    this.embedded = false,
  });

  final String fromName;
  final String toName;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: embedded
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: embedded
          ? null
          : BoxDecoration(
              color: OmTokens.surface2,
              borderRadius: BorderRadius.circular(OmTokens.radius),
              border: Border.all(color: OmTokens.line),
            ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: OmTokens.surface,
              borderRadius: BorderRadius.circular(OmTokens.radiusSm),
              border: Border.all(color: OmTokens.line2),
            ),
            child: const Icon(
              Icons.swap_horiz,
              size: 17,
              color: OmTokens.accentStrong,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _FlowLine(
                  label: '${context.flipperL10n.incomingOrdersFromLabel} ',
                  value: fromName,
                  valueColor: OmTokens.ink,
                ),
                const SizedBox(height: 4),
                _FlowLine(
                  label: '${context.flipperL10n.incomingOrdersToLabel} ',
                  value: toName,
                  valueColor: OmTokens.ink,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowLine extends StatelessWidget {
  const _FlowLine({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: OmTokens.text(fontSize: 14, color: OmTokens.ink2),
        children: [
          TextSpan(text: label),
          TextSpan(
            text: value,
            style: OmTokens.text(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }
}
