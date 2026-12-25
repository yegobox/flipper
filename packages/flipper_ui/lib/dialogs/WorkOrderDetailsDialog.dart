import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:google_fonts/google_fonts.dart';

/// Helper to show work order details dialog
Future<void> showWorkOrderDetailsDialog({
  required BuildContext context,
  required dynamic workOrder,
  VoidCallback? onStart,
  VoidCallback? onRecordOutput,
  VoidCallback? onComplete,
}) {
  return showDialog(
    context: context,
    builder: (context) => WorkOrderDetailsDialog(
      workOrder: workOrder,
      onStart: onStart,
      onRecordOutput: onRecordOutput,
      onComplete: onComplete,
    ),
  );
}

class WorkOrderDetailsDialog extends StatelessWidget {
  const WorkOrderDetailsDialog({
    Key? key,
    required this.workOrder,
    this.onStart,
    this.onRecordOutput,
    this.onComplete,
  }) : super(key: key);

  final dynamic workOrder;
  final VoidCallback? onStart;
  final VoidCallback? onRecordOutput;
  final VoidCallback? onComplete;

  @override
  Widget build(BuildContext context) {
    // The helper builders below read FlipperL10n.current; this dependency
    // rebuilds the dialog when the language changes.
    final l10n = context.flipperL10n;
    final variance = workOrder.variance;
    final varianceColor =
        variance >= 0 ? const Color(0xFF16A34A) : const Color(0xFFE5484D);
    final isCompleted = workOrder.status == 'completed';
    final isPlanned = workOrder.status == 'planned';

    return Dialog(
      elevation: 0,
      backgroundColor: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 700),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.all(24),
              decoration: const BoxDecoration(
                color: Color(0xFF2563EB),
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(24),
                  topRight: Radius.circular(24),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.assignment_outlined,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          workOrder.variantName ??
                              l10n.uiWorkOrderUnknownProduct,
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w700,
                            fontSize: 20,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.uiWorkOrderId(workOrder.id.substring(0, 8)),
                          style: GoogleFonts.poppins(
                            fontSize: 13,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, color: Colors.white),
                    splashRadius: 20,
                  ),
                ],
              ),
            ),

            // Content
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Status Badge
                    _buildStatusBadge(workOrder.status),

                    const SizedBox(height: 24),

                    // Metrics Grid
                    _buildMetricsGrid(workOrder, variance, varianceColor),

                    if (workOrder.materials.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      _buildMaterialsSection(workOrder),
                    ],

                    // Notes
                    if (workOrder.notes != null &&
                        workOrder.notes!.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      _buildNotesSection(workOrder.notes!),
                    ],

                    // Timeline
                    if (workOrder.createdAt != null ||
                        workOrder.startedAt != null ||
                        workOrder.completedAt != null) ...[
                      const SizedBox(height: 24),
                      _buildTimeline(workOrder),
                    ],
                  ],
                ),
              ),
            ),

            // Action Buttons
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F9FE),
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (!isCompleted) ...[
                    if (isPlanned && onStart != null)
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          onStart?.call();
                        },
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: Text(
                          l10n.uiWorkOrderStart,
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          foregroundColor: Colors.white,
                          minimumSize: const Size(0, 48),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    if (isPlanned && onStart != null) const SizedBox(width: 12),
                    if (onRecordOutput != null)
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          onRecordOutput?.call();
                        },
                        icon: const Icon(Icons.add_circle_outline, size: 18),
                        label: Text(
                          l10n.uiWorkOrderRecordOutput,
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          foregroundColor: Colors.white,
                          minimumSize: const Size(0, 48),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    const SizedBox(width: 12),
                  ],
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      side: const BorderSide(color: Color(0xFFE6ECF5)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      l10n.close,
                      style: GoogleFonts.poppins(
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF4A5567),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color statusColor;
    IconData statusIcon;
    String statusLabel;

    switch (status) {
      case 'completed':
        statusColor = const Color(0xFF16A34A);
        statusIcon = Icons.check_circle;
        statusLabel = FlipperL10n.current.uiWorkOrderCompleted;
        break;
      case 'in_progress':
        statusColor = const Color(0xFFE08600);
        statusIcon = Icons.play_circle;
        statusLabel = FlipperL10n.current.uiWorkOrderInProgress;
        break;
      default:
        statusColor = const Color(0xFF7E8AA0);
        statusIcon = Icons.schedule;
        statusLabel = FlipperL10n.current.uiWorkOrderPlanned;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: statusColor, width: 1.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(statusIcon, size: 16, color: statusColor),
          const SizedBox(width: 6),
          Text(
            statusLabel,
            style: GoogleFonts.poppins(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: statusColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsGrid(
    dynamic workOrder,
    double variance,
    Color varianceColor,
  ) {
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 16,
      crossAxisSpacing: 16,
      childAspectRatio: 1.3,
      children: [
        _buildMetricCard(
          FlipperL10n.current.uiWorkOrderPlanned,
          workOrder.plannedQuantity.toStringAsFixed(0),
          Icons.flag_outlined,
          const Color(0xFF2563EB),
        ),
        _buildMetricCard(
          FlipperL10n.current.uiWorkOrderActual,
          workOrder.actualQuantity.toStringAsFixed(0),
          Icons.inventory_2_outlined,
          varianceColor,
        ),
        _buildMetricCard(
          FlipperL10n.current.uiWorkOrderVariance,
          '${variance >= 0 ? '+' : ''}${variance.toStringAsFixed(0)}',
          variance >= 0 ? Icons.trending_up : Icons.trending_down,
          varianceColor,
        ),
        _buildMetricCard(
          FlipperL10n.current.uiWorkOrderEfficiency,
          '${workOrder.efficiency.toStringAsFixed(1)}%',
          Icons.speed,
          workOrder.efficiency >= 100
              ? const Color(0xFF16A34A)
              : workOrder.efficiency >= 90
                  ? const Color(0xFFE08600)
                  : const Color(0xFFE5484D),
        ),
        _buildMetricCard(
          FlipperL10n.current.uiWorkOrderTargetDate,
          _formatDate(workOrder.targetDate),
          Icons.calendar_today,
          const Color(0xFF7E8AA0),
        ),
        if (workOrder.shiftId != null)
          _buildMetricCard(
            FlipperL10n.current.uiWorkOrderShift,
            workOrder.shiftId ?? FlipperL10n.current.uiWorkOrderNotApplicable,
            Icons.access_time,
            const Color(0xFF7E8AA0),
          ),
      ],
    );
  }

  Widget _buildMetricCard(
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F9FE),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(icon, size: 20, color: color),
          const Spacer(),
          Text(
            value,
            style: GoogleFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 11,
              color: const Color(0xFF7E8AA0),
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  /// Each raw material with what the whole order uses.
  Widget _buildMaterialsSection(dynamic workOrder) {
    final quantity = NumberFormat('0.###');
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F9FE),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.inventory_2_outlined,
                size: 18,
                color: Color(0xFF7E8AA0),
              ),
              const SizedBox(width: 8),
              Text(
                FlipperL10n.current.uiWorkOrderMaterials,
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF0B1220),
                ),
              ),
            ],
          ),
          for (final material in workOrder.materials) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    material.name,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      color: const Color(0xFF4A5567),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${quantity.format(material.qtyPerUnit * workOrder.plannedQuantity)} '
                          '${material.unit ?? ''}'
                      .trim(),
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF0B1220),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNotesSection(String notes) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F9FE),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.notes, size: 18, color: Color(0xFF7E8AA0)),
              const SizedBox(width: 8),
              Text(
                FlipperL10n.current.uiWorkOrderNotes,
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF0B1220),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            notes,
            style: GoogleFonts.poppins(
              fontSize: 14,
              color: const Color(0xFF4A5567),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeline(dynamic workOrder) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          FlipperL10n.current.uiWorkOrderTimeline,
          style: GoogleFonts.poppins(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: const Color(0xFF0B1220),
          ),
        ),
        const SizedBox(height: 12),
        if (workOrder.createdAt != null)
          _buildTimelineItem(
            FlipperL10n.current.uiWorkOrderCreated,
            workOrder.createdAt,
            Icons.add_circle_outline,
            const Color(0xFF2563EB),
          ),
        if (workOrder.startedAt != null)
          _buildTimelineItem(
            FlipperL10n.current.uiWorkOrderStarted,
            workOrder.startedAt,
            Icons.play_circle_outline,
            const Color(0xFFE08600),
          ),
        if (workOrder.completedAt != null)
          _buildTimelineItem(
            FlipperL10n.current.uiWorkOrderCompleted,
            workOrder.completedAt,
            Icons.check_circle_outline,
            const Color(0xFF16A34A),
          ),
      ],
    );
  }

  Widget _buildTimelineItem(
    String label,
    DateTime timestamp,
    IconData icon,
    Color color,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF0B1220),
                  ),
                ),
                Text(
                  _formatDateTime(timestamp),
                  style: GoogleFonts.poppins(
                    fontSize: 12,
                    color: const Color(0xFF7E8AA0),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The app language's date ("Nov 26, 2026"); numeric for a locale intl
  /// has no data for (rw).
  String _formatDate(DateTime date) {
    final local = date.toLocal();
    try {
      return DateFormat.yMMMd(FlipperL10n.current.localeName).format(local);
    } catch (_) {
      return '${local.day}/${local.month}/${local.year}';
    }
  }

  String _formatDateTime(DateTime dateTime) {
    final local = dateTime.toLocal();
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return '${_formatDate(local)} $time';
  }
}
