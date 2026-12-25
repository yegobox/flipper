import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/request_branch_names.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/branch_by_id_provider.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// From/To strip. It follows the goods on both sides of a request: from the
/// branch that sends them (`mainBranchId`) to the one that asked for them
/// (`subBranchId`).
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
    // This shop's own name is at hand; only the other branch is looked up.
    final otherId = isIncoming ? request.subBranchId : request.mainBranchId;
    final lookup = otherId == null
        ? null
        : ref.watch(branchByIdProvider(branchId: otherId));
    final lookedUp = lookup?.value?.name;
    return _FlowStrip(
      fromName: isIncoming
          ? activeBranch.name ?? supplierBranchName(request) ?? unknown
          : supplierBranchName(request, lookedUp: lookedUp) ??
                _pendingOr(lookup, unknown),
      toName: isIncoming
          ? requesterBranchName(request, lookedUp: lookedUp) ??
                _pendingOr(lookup, unknown)
          : activeBranch.name ?? requesterBranchName(request) ?? unknown,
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
              color: PosTokens.surface2,
              borderRadius: BorderRadius.circular(PosTokens.radiusMd),
              border: Border.all(color: PosTokens.line),
            ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: PosTokens.surface,
              borderRadius: BorderRadius.circular(PosTokens.radiusSm),
              border: Border.all(color: PosTokens.line),
            ),
            child: const Icon(
              Icons.swap_horiz,
              size: 17,
              color: PosTokens.blue,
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
                ),
                const SizedBox(height: 4),
                _FlowLine(
                  label: '${context.flipperL10n.incomingOrdersToLabel} ',
                  value: toName,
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
  const _FlowLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: PosTokens.body.copyWith(fontSize: 14, color: PosTokens.ink2),
        children: [
          TextSpan(text: label),
          TextSpan(
            text: value,
            style: PosTokens.bodyStrong.copyWith(fontSize: 14),
          ),
        ],
      ),
    );
  }
}
