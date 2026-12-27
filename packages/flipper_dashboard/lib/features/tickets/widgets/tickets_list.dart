import 'dart:async';
import 'dart:math' as math;

import 'package:flipper_dashboard/mobile_checkout_launcher.dart';
import 'package:flipper_dashboard/dialog_status.dart';
import 'package:flipper_dashboard/utils/resume_transaction_helper.dart';
import 'package:flipper_dashboard/utils/ticket_handover_finalize.dart';
import 'package:flipper_dashboard/utils/ticket_workflow_complete_launcher.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/services/park_transaction_service.dart';
import 'package:flipper_models/services/resume_transaction_service.dart';
import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/providers/park_transaction_provider.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_models/providers/ticket_selection_provider.dart';
import 'package:flipper_models/providers/tickets_provider.dart';
import 'package:flipper_models/providers/kitchen_orders_provider.dart';
import 'package:flipper_dashboard/features/kitchen_display/kitchen_stage.dart';
import 'package:flipper_models/helpers/ticket_review_actions.dart';
import 'package:flipper_models/helpers/pending_sale_cart_cleanup.dart';
import 'package:flipper_models/helpers/ticket_resume_guard.dart';
import 'package:flipper_models/order_form_whatsapp_client.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.dialogs.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stacked/stacked.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_ui/dialogs/ResumeTicketDialog.dart';
import '../models/ticket_status.dart';
import '../providers/handover_staff_provider.dart';
import '../utils/order_form_pdf.dart';
import '../utils/ticket_pdf_presenter.dart';
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'handover_staff_picker_panel.dart';

// import 'ticket_tile.dart';

const Color _kLoanPurple = Color(0xFF6B4EA2);
const Color _kLayawayTeal = Color(0xFF0D9488);
const Color _kRegularGreen = Color(0xFF2E7D32);
const Color _kAccentBlue = Color(0xff006AFE);
const Color _kCollectBlue = Color(0xFF2F6FED);
const Color _kProgressOrange = Color(0xFFE08A2E);
const Color _kAwaitingBg = Color(0xFFFEF3C7);
const Color _kAwaitingFg = Color(0xFF92400E);

bool _isStructuredLoanTicket(ITransaction t) {
  if (t.isLoan != true) return false;
  final installments = t.totalInstallments ?? 1;
  final auto = t.isAutoBilled == true;
  return installments > 1 || auto;
}

bool _isLayawayTicket(ITransaction t) {
  if (t.isLoan != true) return false;
  return !_isStructuredLoanTicket(t);
}

String _ticketDisplayRef(ITransaction ticket) {
  final r = ticket.reference?.trim();
  if (r != null && r.isNotEmpty) return r.toUpperCase();
  final id = ticket.id;
  if (id.length >= 6) return id.substring(0, 6).toUpperCase();
  return id.toUpperCase();
}

/// Paid amount for ticket cards: live tender sums when present, else the
/// synced ticket [ITransaction.cashReceived] (same field updated on partial pay).
double _paidAmountForTicket(
  ITransaction ticket,
  Map<String, double> paymentSumsByTxnId,
) {
  final fromRecords = paymentSumsByTxnId[ticket.id] ?? 0.0;
  final fromTicket = ticket.cashReceived ?? 0.0;
  return math.max(fromRecords, fromTicket);
}

String _customerInitials(ITransaction t) {
  final name = (t.customerName ?? t.ticketName ?? '').trim();
  if (name.isEmpty) return '?';
  final parts = name.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
  if (parts.length >= 2) {
    final a = parts[0].isNotEmpty ? parts[0][0] : '';
    final b = parts[1].isNotEmpty ? parts[1][0] : '';
    return ('$a$b').toUpperCase();
  }
  final single = parts[0];
  if (single.length >= 2) return single.substring(0, 2).toUpperCase();
  return single[0].toUpperCase();
}

/// Search bar for filtering tickets by metadata (customer name, phone, etc.)
class TicketSearchBar extends StatefulWidget {
  final String hintText;
  final ValueChanged<String> onChanged;

  const TicketSearchBar({
    super.key,
    required this.hintText,
    required this.onChanged,
  });

  @override
  State<TicketSearchBar> createState() => _TicketSearchBarState();
}

class _TicketSearchBarState extends State<TicketSearchBar> {
  late final TextEditingController _controller;
  late final VoidCallback _listener;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _listener = () => setState(() {});
    _controller.addListener(_listener);
  }

  @override
  void dispose() {
    _controller.removeListener(_listener);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        hintText: widget.hintText,
        hintStyle: GoogleFonts.outfit(fontSize: 14, color: Colors.grey[600]),
        prefixIcon: Icon(Icons.search, color: Colors.grey[600], size: 22),
        suffixIcon: _controller.text.isNotEmpty
            ? IconButton(
                icon: Icon(Icons.clear, size: 20, color: Colors.grey[600]),
                onPressed: () {
                  _controller.clear();
                  widget.onChanged('');
                },
              )
            : null,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[300]!),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[300]!),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _kAccentBlue, width: 1.2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
      ),
      style: GoogleFonts.outfit(fontSize: 15),
    );
  }
}

mixin TicketsListMixin<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  final _dialogService = locator<DialogService>();
  List<ITransaction> _currentTickets = [];
  String _searchQuery = '';

  /// all | loan | layaway | regular — drives chip row and list filtering
  String _ticketKindFilter = 'all';
  bool _sortNewestFirst = true;

  String get ticketKindFilter => _ticketKindFilter;

  void updateTicketKindFilter(String value) {
    if (_ticketKindFilter == value) return;
    setState(() => _ticketKindFilter = value);
  }

  List<ITransaction> getCurrentTickets() => _currentTickets;

  List<ITransaction> _applyTicketTypeFilter(List<ITransaction> tickets) {
    switch (_ticketKindFilter) {
      case 'loan':
        return tickets.where((t) => t.isLoan == true).toList();
      case 'layaway':
        return tickets.where(_isLayawayTicket).toList();
      case 'regular':
        return tickets.where((t) => t.isLoan != true).toList();
      default:
        return tickets;
    }
  }

  void _sortTicketList(List<ITransaction> list) {
    list.sort((a, b) {
      final da =
          a.createdAt ?? a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final db =
          b.createdAt ?? b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final c = db.compareTo(da);
      return _sortNewestFirst ? c : -c;
    });
  }

  Future<bool> canDeleteTicket(ITransaction ticket) async {
    if (kDebugMode || ProxyService.box.enableDebug() == true) {
      return true;
    }
    if (isTicketDeleteBlockedByReviewWorkflow(ticket.status)) {
      return false;
    }
    final totalPaid = await ProxyService.getStrategy(Strategy.capella)
        .getTotalPaidForTransaction(
          transactionId: ticket.id,
          branchId: ticket.branchId ?? '',
        );
    return (totalPaid ?? 0.0) <= 0;
  }

  bool _isDeleting = false;
  int _deletedCount = 0;
  int _totalCount = 0;

  /// Ticket whose WhatsApp recipient panel is open (list stays visible).
  ITransaction? _whatsAppPickerTicket;

  static const double _whatsAppPickerPanelWidth = 380;

  /// Id of the ticket whose Collect / Complete button is mid-flow, so its card
  /// shows a spinner and blocks re-taps until the hand-off completes.
  String? _collectingTicketId;

  bool get _ticketReviewWorkflowEnabled =>
      ProxyService.settings.enableTicketReviewWorkflow;

  Future<void> deleteSelectedTickets(Set<String> selectedIds) async {
    final List<String> failedDeletions = [];
    final List<String> skippedTickets = [];
    final List<String> successfulDeletions = [];

    // Initialize progress tracking
    _isDeleting = true;
    _totalCount = selectedIds.length;
    _deletedCount = 0;
    if (mounted) setState(() {});

    try {
      for (final ticketId in selectedIds) {
        try {
          final ticket = _currentTickets.firstWhere((t) => t.id == ticketId);

          if (!(await canDeleteTicket(ticket))) {
            skippedTickets.add(
              'Ticket #${ticket.reference ?? ticket.id.substring(0, 6).toUpperCase()}',
            );
            continue;
          }

          // Use smart deletion that works across Capella and CloudSync
          final success = await ticket.deleteSmart();
          if (success) {
            successfulDeletions.add(ticketId);
          } else {
            failedDeletions.add(ticketId);
          }
        } catch (e) {
          talker.error('Failed to delete ticket $ticketId: $e');
          failedDeletions.add(ticketId);
        }

        // Update progress after each deletion
        _deletedCount++;
        if (mounted) setState(() {});
      }

      // Refresh the UI after deletion attempts
      if (mounted) setState(() {});

      if (skippedTickets.isNotEmpty && mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketsSkippedCannotDelete(skippedTickets.length),
          type: NotificationType.warning,
        );
      }

      // Throw error only if all deletions failed
      if (failedDeletions.length == selectedIds.length &&
          selectedIds.length > skippedTickets.length) {
        throw Exception('Failed to delete all selected tickets');
      } else if (failedDeletions.isNotEmpty) {
        throw Exception(
          'Failed to delete ${failedDeletions.length} out of ${selectedIds.length} tickets',
        );
      }
    } finally {
      // Reset progress tracking
      _isDeleting = false;
      _totalCount = 0;
      _deletedCount = 0;
      if (mounted) setState(() {});
    }
  }

  /// Returns true if ticket matches the search query (case-insensitive)
  bool _matchesSearch(ITransaction t, String query) {
    if (query.isEmpty) return true;
    final q = query.trim().toLowerCase();
    final fields = [
      t.id,
      t.reference,
      t.customerName,
      t.customerPhone,
      t.ticketName,
      t.note,
      t.transactionNumber,
      t.subTotal?.toString(),
      t.invoiceNumber?.toString(),
    ];
    return fields.any(
      (f) => f != null && f.toString().toLowerCase().contains(q),
    );
  }

  /// Builds the main ticket section (single-column list on all screen sizes).
  Widget buildTicketSection(BuildContext context, {Widget? filterChips}) {
    return ViewModelBuilder.nonReactive(
      viewModelBuilder: () => CoreViewModel(),
      builder: (context, model, child) {
        Widget column(bool compact) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isDeleting)
              LinearProgressIndicator(
                backgroundColor: Colors.grey[200],
                valueColor: const AlwaysStoppedAnimation<Color>(Colors.blue),
                value: _totalCount > 0 ? _deletedCount / _totalCount : null,
              ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12.0 : 16.0,
                vertical: 8.0,
              ),
              child: compact
                  ? Row(
                      children: [
                        Expanded(
                          child: TicketSearchBar(
                            hintText: context.flipperL10n.ticketSearchHint,
                            onChanged: (value) =>
                                setState(() => _searchQuery = value),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _buildSortButton(context),
                      ],
                    )
                  : TicketSearchBar(
                      hintText: context.flipperL10n.ticketSearchHint,
                      onChanged: (value) =>
                          setState(() => _searchQuery = value),
                    ),
            ),
            if (filterChips != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 12 : 16,
                  0,
                  compact ? 12 : 16,
                  8,
                ),
                child: filterChips,
              ),
            Expanded(
              child: _buildTicketsPaneWithWhatsAppPicker(
                context,
                compact: compact,
              ),
            ),
          ],
        );
        return LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth <
                PosLayoutBreakpoints.mobileLayoutMaxWidth;
            if (constraints.hasBoundedHeight) {
              return column(compact);
            }
            final mq = MediaQuery.sizeOf(context);
            final h = (mq.height > 0 ? mq.height : 640.0) * 0.82;
            final w = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : (mq.width > 0 ? mq.width : 360.0);
            return SizedBox(width: w, height: h, child: column(compact));
          },
        );
      },
    );
  }

  /// Phones sort from an icon next to search instead of the section dropdown.
  Widget _buildSortButton(BuildContext context) {
    final l10n = context.flipperL10n;
    return PopupMenuButton<bool>(
      key: const ValueKey('tickets_sort_button'),
      tooltip: l10n.ticketSort,
      initialValue: _sortNewestFirst,
      onSelected: (v) => setState(() => _sortNewestFirst = v),
      itemBuilder: (context) => [
        CheckedPopupMenuItem(
          value: true,
          checked: _sortNewestFirst,
          child: Text(l10n.ticketSortNewest),
        ),
        CheckedPopupMenuItem(
          value: false,
          checked: !_sortNewestFirst,
          child: Text(l10n.ticketSortOldest),
        ),
      ],
      child: Container(
        width: 48,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.grey[300]!),
        ),
        child: const Icon(Icons.swap_vert_rounded, color: PosTokens.ink2),
      ),
    );
  }

  Widget _buildTicketsPaneWithWhatsAppPicker(
    BuildContext context, {
    bool compact = false,
  }) {
    return Consumer(
      builder: (context, ref, _) {
        final ticketsAsync = ref.watch(visibleTicketsProvider);
        final paymentSumsAsync = ref.watch(ticketsPaymentSumsProvider);
        final paymentSums = paymentSumsAsync.hasValue
            ? paymentSumsAsync.requireValue
            : const <String, double>{};

        Widget ticketPane;
        final tickets = ticketsAsync.value;
        if (tickets != null) {
          ticketPane = _buildTicketList(
            context,
            tickets,
            paymentSumsByTxnId: paymentSums,
            compact: compact,
          );
        } else {
          ticketPane = ticketsAsync.when(
            data: (data) => _buildTicketList(
              context,
              data,
              paymentSumsByTxnId: paymentSums,
              compact: compact,
            ),
            loading: () => _buildLoadingState(context),
            error: (error, stack) => _buildErrorState(error.toString()),
          );
        }

        final pickerTicket = _whatsAppPickerTicket;
        if (pickerTicket == null) return ticketPane;

        final panel = DecoratedBox(
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(left: BorderSide(color: Color(0xFFE5E7EB))),
            boxShadow: [
              BoxShadow(
                color: Color(0x14000000),
                offset: Offset(-4, 0),
                blurRadius: 16,
              ),
            ],
          ),
          child: HandoverStaffPickerPanel(
            key: ValueKey('wa-picker-${pickerTicket.id}'),
            ticket: pickerTicket,
            isSending: _sendingOrderFormWhatsAppTicketIds.contains(
              pickerTicket.id,
            ),
            onClose: _closeWhatsAppPicker,
            onStaffSelected: (member) =>
                unawaited(_sendOrderFormWhatsAppTo(member, pickerTicket)),
          ),
        );

        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final useOverlay =
                width <
                PosLayoutBreakpoints.mobileLayoutMaxWidth +
                    _whatsAppPickerPanelWidth;

            if (useOverlay) {
              final panelWidth = (width * 0.88).clamp(
                280.0,
                _whatsAppPickerPanelWidth,
              );
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  ticketPane,
                  Positioned(
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: panelWidth,
                    child: panel,
                  ),
                ],
              );
            }

            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: ticketPane),
                SizedBox(width: _whatsAppPickerPanelWidth, child: panel),
              ],
            );
          },
        );
      },
    );
  }

  void _openWhatsAppPicker(ITransaction ticket) {
    if (_sendingOrderFormWhatsAppTicketIds.contains(ticket.id)) return;
    setState(() => _whatsAppPickerTicket = ticket);
  }

  void _closeWhatsAppPicker() {
    if (_whatsAppPickerTicket == null) return;
    setState(() => _whatsAppPickerTicket = null);
  }

  Widget _buildLoadingState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // QuickBooks-style circular loader
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              valueColor: AlwaysStoppedAnimation<Color>(
                Theme.of(context).primaryColor,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            context.flipperL10n.ticketsLoading,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey[600],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyAfterFilter(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.filter_alt_off, size: 56, color: Colors.grey[400]),
          const SizedBox(height: 12),
          Text(
            context.flipperL10n.ticketsNoneInCategory,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey[700],
            ),
          ),
          Text(
            context.flipperL10n.ticketsTryAnotherFilter,
            style: GoogleFonts.outfit(fontSize: 14, color: Colors.grey[600]),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader({
    required String title,
    required Color accentColor,
    required int count,
    bool compact = false,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 4 : 12, 4, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 4,
            height: 22,
            decoration: BoxDecoration(
              color: accentColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            title,
            style: GoogleFonts.outfit(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: accentColor,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.grey[200],
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count',
              style: GoogleFonts.outfit(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.grey[700],
              ),
            ),
          ),
          const Spacer(),
          if (!compact)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey[300]!),
                borderRadius: BorderRadius.circular(8),
                color: Colors.white,
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<bool>(
                  value: _sortNewestFirst,
                  isDense: true,
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Colors.black87,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: true,
                      child: Text(context.flipperL10n.ticketSortNewest),
                    ),
                    DropdownMenuItem(
                      value: false,
                      child: Text(context.flipperL10n.ticketSortOldest),
                    ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => _sortNewestFirst = v);
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<_TicketListEntry> _flattenTicketEntries(
    List<ITransaction> typeFiltered,
  ) {
    final loanTickets = typeFiltered.where((t) => t.isLoan == true).toList();
    final nonLoanTickets = typeFiltered.where((t) => t.isLoan != true).toList();
    final l10n = context.flipperL10n;
    final loanTitle = l10n.ticketsLoanSection.toUpperCase();
    final layawayTitle = l10n.ticketsLayawaySection.toUpperCase();
    final regularTitle = l10n.ticketsRegularSection.toUpperCase();

    String loanSectionTitle() {
      switch (_ticketKindFilter) {
        case 'layaway':
          return layawayTitle;
        case 'loan':
          return loanTitle;
        default:
          return loanTitle;
      }
    }

    Color loanSectionAccent() {
      if (_ticketKindFilter == 'layaway') return _kLayawayTeal;
      return _kLoanPurple;
    }

    void addSection(
      List<_TicketListEntry> out,
      String title,
      Color accent,
      List<ITransaction> list,
    ) {
      if (list.isEmpty) return;
      out.add(
        _TicketListEntry.header(
          title: title,
          accentColor: accent,
          count: list.length,
        ),
      );
      for (final ticket in list) {
        out.add(_TicketListEntry.ticket(ticket));
      }
    }

    final entries = <_TicketListEntry>[];
    switch (_ticketKindFilter) {
      case 'loan':
        addSection(entries, loanTitle, _kLoanPurple, typeFiltered);
        break;
      case 'layaway':
        addSection(entries, layawayTitle, _kLayawayTeal, typeFiltered);
        break;
      case 'regular':
        addSection(entries, regularTitle, _kRegularGreen, typeFiltered);
        break;
      default:
        addSection(
          entries,
          loanSectionTitle(),
          loanSectionAccent(),
          loanTickets,
        );
        addSection(entries, regularTitle, _kRegularGreen, nonLoanTickets);
    }
    return entries;
  }

  /// Single-column scrollable list (matches design on all screen sizes).
  Widget _buildTicketList(
    BuildContext context,
    List<ITransaction> tickets, {
    required Map<String, double> paymentSumsByTxnId,
    bool compact = false,
  }) {
    final searchFiltered = tickets
        .where((t) => _matchesSearch(t, _searchQuery))
        .toList();

    if (searchFiltered.isEmpty) {
      return _buildEmptySearchOrNoTickets(context, tickets.isEmpty);
    }

    final typeFiltered = _applyTicketTypeFilter(searchFiltered);
    if (typeFiltered.isEmpty) {
      return _buildEmptyAfterFilter(context);
    }

    _sortTicketList(typeFiltered);
    _currentTickets = typeFiltered;

    final entries = _flattenTicketEntries(typeFiltered);

    return Column(
      children: [
        if (_isDeleting)
          LinearProgressIndicator(
            value: _totalCount > 0 ? _deletedCount / _totalCount : null,
            backgroundColor: Colors.grey[200],
            valueColor: AlwaysStoppedAnimation<Color>(
              Theme.of(context).primaryColor,
            ),
            minHeight: 3,
          ),
        Expanded(
          child: ListView.builder(
            // Phones: room under the last card for the Create ticket FAB.
            padding: compact
                ? const EdgeInsets.only(bottom: 96)
                : EdgeInsets.zero,
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              if (entry.isHeader) {
                return _buildSectionHeader(
                  title: entry.sectionTitle!,
                  accentColor: entry.accentColor!,
                  count: entry.sectionCount!,
                  compact: compact,
                );
              }
              final ticket = entry.ticket!;
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 12.0,
                  vertical: compact ? 6 : 5,
                ),
                child: Consumer(
                  builder: (context, ref, _) {
                    final isSelected = ref.watch(
                      ticketSelectionProvider.select(
                        (s) => s.contains(ticket.id),
                      ),
                    );
                    final canCollect = ref.watch(canCollectPosPaymentProvider);
                    // Compact cards have no checkbox: once anything is
                    // selected, a tap toggles instead of opening the ticket.
                    final selecting =
                        compact &&
                        canCollect &&
                        ref.watch(
                          ticketSelectionProvider.select((s) => s.isNotEmpty),
                        );
                    void toggleSelected() => ref
                        .read(ticketSelectionProvider.notifier)
                        .toggleSelection(ticket.id);
                    final userId = ProxyService.box.getUserId();
                    final canRecordHandover = ref.watch(
                      featureAccessProvider(
                        userId: userId ?? '',
                        featureName: AppFeature.StockHandover,
                      ),
                    );
                    final reviewWorkflowOn = _ticketReviewWorkflowEnabled;
                    final isParked =
                        (ticket.status ?? '').toLowerCase() == PARKED;
                    // A resumed ticket (PENDING) stays listed so it can never
                    // be lost: open it again here, or take it over from a till
                    // that went away.
                    final resumedPlace = resumedTicketPlace(
                      ticket,
                      deviceId: ref.watch(saleDeviceIdProvider).value,
                      userId: userId,
                    );
                    final isResumed = resumedPlace != ResumedTicketPlace.queued;
                    final isAwaitingHandover =
                        (ticket.status ?? '') == AWAITING_HANDOVER;
                    // One branch-wide observer; each card selects its own
                    // stage so a kitchen move rebuilds only that card.
                    final kitchenStage = ref.watch(
                      kitchenOrderStagesProvider.select(
                        (async) => async.value?[ticket.id],
                      ),
                    );
                    final isWhatsAppPickerActive =
                        _whatsAppPickerTicket?.id == ticket.id;
                    return TicketCard(
                      key: ValueKey(ticket.id),
                      ticket: ticket,
                      isSelected: isSelected,
                      isWhatsAppPickerActive: isWhatsAppPickerActive,
                      // Prefer live payment-record sums; fall back to
                      // cashReceived on the synced ticket so peers still show
                      // Partial/PAID if tender docs arrive slightly later.
                      paidAmount: _paidAmountForTicket(
                        ticket,
                        paymentSumsByTxnId,
                      ),
                      showCollect: canCollect && (isParked || isResumed),
                      resumedPlace: resumedPlace,
                      collectLabel: switch (resumedPlace) {
                        ResumedTicketPlace.thisTill =>
                          context.flipperL10n.ticketGoToCart,
                        ResumedTicketPlace.otherTill =>
                          context.flipperL10n.ticketTakeOver,
                        ResumedTicketPlace.queued => null,
                      },
                      showComplete:
                          reviewWorkflowOn &&
                          canCollect &&
                          !isParked &&
                          !isResumed &&
                          !(isAwaitingHandover && canRecordHandover),
                      // Resume only for parked tickets — WAITING / handover rows
                      // must not be yanked into the till cart.
                      showResume: !reviewWorkflowOn && canCollect && isParked,
                      canManage: canCollect,
                      kitchenStage: kitchenStage,
                      // Any viewer of an open ticket can send it — waiters
                      // are the ones who do. Never touches ticket status.
                      // Served tickets can go back for another round.
                      onSendToKitchen:
                          isParked &&
                              (kitchenStage == null ||
                                  kitchenStage == KitchenStage.served)
                          ? () => unawaited(_sendTicketToKitchen(ticket))
                          : null,
                      isSendingToKitchen: _sendingToKitchenTicketIds.contains(
                        ticket.id,
                      ),
                      isCollecting: _collectingTicketId == ticket.id,
                      showRecordHandover: canRecordHandover,
                      isPrintingOrderForm: _printingTicketIds.contains(
                        ticket.id,
                      ),
                      isSendingOrderFormWhatsApp:
                          _sendingOrderFormWhatsAppTicketIds.contains(
                            ticket.id,
                          ),
                      orderFormWhatsAppSent: _sentOrderFormWhatsAppTicketIds
                          .contains(ticket.id),
                      compact: compact,
                      onLongPress: compact && canCollect
                          ? toggleSelected
                          : null,
                      onTap: selecting
                          ? toggleSelected
                          : isResumed
                          ? () => unawaited(
                              _openResumedTicket(ticket, resumedPlace),
                            )
                          : () => _handleTicketTap(ticket),
                      onCollect: isResumed
                          ? () => unawaited(
                              _openResumedTicket(ticket, resumedPlace),
                            )
                          : () => unawaited(_collectTillTicket(ticket)),
                      onComplete: () =>
                          unawaited(_completeTicket(context, ticket)),
                      onRecordHandover: () =>
                          unawaited(_recordHandover(ticket)),
                      onPrintOrderForm: () =>
                          unawaited(_printReviewedTicketOrderForm(ticket)),
                      // Reviewed tickets print from the stepper instead.
                      onPrint: (ticket.status ?? '') == AWAITING_HANDOVER
                          ? null
                          : () => unawaited(_printTicketBill(ticket)),
                      onSendOrderFormWhatsApp: () =>
                          _openWhatsAppPicker(ticket),
                      onDelete: () => _deleteTicket(ticket),
                      onSelectionChanged: (_) => toggleSelected(),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Ticket Review + Handover workflow: complete a ticket from the list —
  /// reviewed tickets finalize handover; others run the same Pay path as
  /// [QuickSellingView] (send for review when fully paid).
  Future<void> _completeTicket(
    BuildContext context,
    ITransaction ticket,
  ) async {
    if (_collectingTicketId != null) return;
    if (!_ticketReviewWorkflowEnabled) {
      await _handleTicketTap(ticket);
      return;
    }

    setState(() => _collectingTicketId = ticket.id);
    try {
      if ((ticket.status ?? '') == AWAITING_HANDOVER) {
        await _recordHandover(ticket);
        return;
      }
      await runTicketWorkflowCompleteFromList(context, ref, ticket);
    } finally {
      if (mounted) setState(() => _collectingTicketId = null);
    }
  }

  /// Resume a parked ticket into settling mode for till payment collection.
  /// [takeOver]: see [ResumeTransactionService.resume].
  Future<void> _collectTillTicket(
    ITransaction ticket, {
    bool takeOver = false,
  }) async {
    // Ignore re-taps while this ticket is already being collected.
    if (_collectingTicketId != null) return;
    setState(() => _collectingTicketId = ticket.id);
    try {
      final ok = await _handOffTicketToCheckout(
        ticket,
        asSettling: true,
        takeOver: takeOver,
      );
      if (!ok || !mounted) return;
    } finally {
      if (mounted) setState(() => _collectingTicketId = null);
    }
  }

  /// Opens a resumed (PENDING) ticket: straight back into this till's cart
  /// when it is ours, otherwise a confirmed take-over from the till that has it
  /// — typically one that was closed before the ticket was paid or re-parked.
  ///
  /// Take-over re-reads the row first: the other till may have paid or
  /// re-parked it since the list rendered. Then it is an ordinary Collect —
  /// resume re-stamps this device and user, and the other till's
  /// ownership guard drops it from its cart.
  Future<void> _openResumedTicket(
    ITransaction ticket,
    ResumedTicketPlace place,
  ) async {
    if (_collectingTicketId != null) return;
    if (!ref.read(canCollectPosPaymentProvider)) return;
    if (place != ResumedTicketPlace.otherTill) {
      await _collectTillTicket(ticket);
      return;
    }

    final holder = await _agentDisplayName(ticket.agentId);
    if (!mounted) return;
    final l10n = context.flipperL10n;
    final lastActivity = ticket.lastTouched ?? ticket.updatedAt;
    final minutes = lastActivity == null
        ? null
        : DateTime.now().difference(lastActivity.toLocal()).inMinutes;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.ticketTakeOverTitle),
        content: Text(
          l10n.ticketTakeOverBody(
            holder ?? l10n.ticketStaffFallback,
            minutes == null || minutes < 0 ? 0 : minutes,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.ticketTakeOver),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final fresh = await _readTicketRow(ticket.id, ticket.branchId ?? '');
    if (!mounted) return;
    if (fresh == null ||
        (fresh.status ?? '').toLowerCase() != PENDING.toLowerCase()) {
      showCustomSnackBarUtil(
        context,
        l10n.ticketNoLongerOpen,
        type: NotificationType.warning,
      );
      return;
    }
    // The operator confirmed a take-over from the holder the dialog named. If
    // another till or user has picked the ticket up since, that confirmation
    // does not cover them, and `takeOver` would skip the server-side guard.
    if (fresh.deviceId != ticket.deviceId || fresh.agentId != ticket.agentId) {
      showCustomSnackBarUtil(
        context,
        l10n.ticketOpenOnAnotherDevice,
        type: NotificationType.warning,
      );
      return;
    }
    await _collectTillTicket(fresh, takeOver: true);
  }

  /// Ticket row from the local store, optionally asking the server once.
  Future<ITransaction?> _readTicketRow(
    String id,
    String branchId, {
    bool awaitRemote = false,
  }) {
    return ProxyService.getStrategy(
      Strategy.capella,
    ).getTransaction(id: id, branchId: branchId, awaitRemote: awaitRemote);
  }

  /// Display name for [agentId], or null when it does not resolve locally.
  Future<String?> _agentDisplayName(String? agentId) async {
    if (agentId == null || agentId.isEmpty) return null;
    try {
      final tenant = await ProxyService.strategy.tenant(
        userId: agentId,
        fetchRemote: false,
      );
      final name = tenant?.name?.trim();
      return (name == null || name.isEmpty) ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// Dialog to update ticket status or resume
  /// Uses the screen's own [State.context] (guarded by [mounted]) rather than a
  /// row context: resuming removes this ticket from the parked list, destroying
  /// the row element mid-await.
  Future<void> _handleTicketTap(ITransaction ticket) async {
    // Paid and reviewed: it never goes back to the cart. All that is left is
    // handing it over, for staff who may.
    if (ticket.status == AWAITING_HANDOVER) {
      final mayHandOver = ref.read(
        featureAccessProvider(
          userId: locator<LocalStorage>().getUserId() ?? '',
          featureName: AppFeature.StockHandover,
        ),
      );
      if (mayHandOver) await _recordHandover(ticket);
      return;
    }
    // Staff cannot collect payment — ticket rows stay informational.
    if (!ref.read(canCollectPosPaymentProvider)) {
      return;
    }
    // Without review workflow, only parked tickets may be resumed into the till.
    if (!_ticketReviewWorkflowEnabled &&
        (ticket.status ?? '').toLowerCase() != PARKED) {
      return;
    }
    // Ignore re-taps while a handoff is already in flight (double-resume hung
    // Ditto write locks in production logs).
    if (_collectingTicketId != null) return;
    // Phones go straight to checkout: the summary sheet only repeated what
    // checkout shows, and its pop after the hand-off removed the checkout
    // route that had just been pushed on top of it.
    if (MediaQuery.sizeOf(context).width < 600) {
      await _collectTillTicket(ticket);
      return;
    }
    setState(() => _collectingTicketId = ticket.id);
    var resumeSucceeded = false;
    try {
      await showResumeTicketDialog(
        context: context,
        ticket: ticket,
        onResume: (t) async {
          resumeSucceeded = await _handOffTicketToCheckout(t, asSettling: true);
        },
      );
    } finally {
      if (mounted) setState(() => _collectingTicketId = null);
    }
    if (!resumeSucceeded || !mounted) return;
    showCustomSnackBarUtil(
      context,
      context.flipperL10n.ticketOrderResumed,
      type: NotificationType.success,
    );
  }

  /// Shared Collect / Resume handoff: resume in Capella, prime cart, enter
  /// settling (so Pay targets this ticket), navigate back to checkout.
  ///
  /// Captures park time from [ticket.lastTouched] **before** resume bumps it,
  /// and stores [ticket] as [SettlingTillTicket.ticketSnapshot] so Pay does not
  /// fall through to the collector's empty pending cart while
  /// [transactionByIdProvider] loads.
  /// Takes no [BuildContext]: the caller used to pass the tapped row's context,
  /// but [_resumeOrder] flips this ticket to PENDING and invalidates the ticket
  /// providers, so the row leaves the parked list and its element is destroyed
  /// while this method is still awaiting. Reading `MediaQuery.sizeOf` off that
  /// defunct element threw "Null check operator used on a null value" out of
  /// `Element.widget` — *before* the close below ran, which is why Collect left
  /// the tickets page open with no error shown (the throw escaped through
  /// `unawaited`). [mounted] does not catch it: it tracks this screen's State,
  /// not the row. The screen's own [State.context] stays valid while mounted.
  Future<bool> _handOffTicketToCheckout(
    ITransaction ticket, {
    required bool asSettling,
    bool takeOver = false,
  }) async {
    // Every exit from this method is logged with the same `[collect-handoff]`
    // tag: "Collect did not close the tickets page" has several possible causes
    // (slow resume still awaiting the orphan-cart sweep, an aborted re-park, an
    // unmounted route) and the tag says which one happened, and whether the
    // close was actually reached.
    final handoffWatch = Stopwatch()..start();
    void logHandoff(String outcome) {
      talker.info(
        '[collect-handoff] txn=${ticket.id} outcome=$outcome '
        'asSettling=$asSettling elapsedMs=${handoffWatch.elapsedMilliseconds}',
      );
    }

    // Already settling this ticket — just return to checkout. Effective, not
    // live: a session rebuilt from the cart (its in-memory hand-off was lost)
    // still owns a PENDING ticket, and collecting a second one without
    // re-parking it first would strand it off the till queue.
    final currentSettling = ref.read(effectiveSettlingTillTicketProvider);
    if (currentSettling != null && currentSettling.transactionId == ticket.id) {
      logHandoff('already-settling-close');
      if (MediaQuery.sizeOf(context).width < 600) {
        unawaited(openMobileCheckoutForTransaction(context, ref, ticket));
      } else {
        locator<RouterService>().back();
      }
      return true;
    }

    // If another ticket is mid-settle, re-park it first. Abort if that fails so
    // we never clear settling while leaving A as orphan PENDING.
    if (currentSettling != null &&
        currentSettling.transactionId.isNotEmpty &&
        currentSettling.transactionId != ticket.id) {
      final reparked = await _reparkSettlingTicket(currentSettling);
      if (!reparked) {
        logHandoff('aborted-prior-repark-failed');
        return false;
      }
    }

    final parkedAt = ticket.lastTouched ?? ticket.createdAt ?? DateTime.now();

    final ok = await _resumeOrder(ticket, takeOver: takeOver);
    // Resume awaits clearPendingSaleCartsExcept, which sweeps every orphan
    // pending cart on this branch; with a large backlog that is seconds of Ditto
    // write work before the close below can run.
    talker.info(
      '[collect-handoff] txn=${ticket.id} resumeOk=$ok '
      'resumeMs=${handoffWatch.elapsedMilliseconds}',
    );
    if (!ok) {
      logHandoff('resume-failed');
      return false;
    }
    if (!mounted) {
      // Capella already flipped this ticket to PENDING; put it back on the
      // till queue so it is not lost when the Tickets route was disposed mid-handoff.
      logHandoff('unmounted-after-resume');
      unawaited(_emergencyReparkResumedTicket(ticket));
      return false;
    }

    if (!asSettling) {
      logHandoff('resume-only-no-close');
      return true;
    }

    final staffFallback = context.flipperL10n.ticketStaffFallback;
    final creatorName =
        await _agentDisplayName(ticket.agentId) ?? staffFallback;

    final settlingBranchId = ticket.branchId ?? ProxyService.box.getBranchId();

    List<TransactionItem> seedItems = const <TransactionItem>[];
    try {
      seedItems = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            transactionId: ticket.id,
            branchId: settlingBranchId,
            active: true,
          );
    } catch (e, st) {
      talker.warning('Collect: seed items prefetch failed: $e', st);
    }
    // A parked ticket always has a positive subTotal, so no lines here means
    // the ticket row synced before its lines did: they are still on the device
    // that created it. Give them a moment to arrive rather than open an empty
    // cart; the checkout keeps waiting (and says so) if they don't.
    final awaitingLines = seedItems.isEmpty && (ticket.subTotal ?? 0) > 0;
    final seedWatch = Stopwatch()..start();
    if (awaitingLines) {
      seedItems = await _awaitTicketLines(
        transactionId: ticket.id,
        branchId: settlingBranchId,
      );
    }
    talker.info(
      '[collect-seed] txn=${ticket.id} branch=$settlingBranchId '
      'ticketBranch=${ticket.branchId} boxBranch=${ProxyService.box.getBranchId()} '
      'seedCount=${seedItems.length} awaitingLines=$awaitingLines'
      '${awaitingLines ? ' waitedMs=${seedWatch.elapsedMilliseconds}' : ''}',
    );
    if (!mounted) {
      logHandoff('unmounted-after-seed');
      unawaited(_emergencyReparkResumedTicket(ticket));
      return false;
    }

    ticket.status = PENDING;
    ref.read(settlingTillTicketProvider.notifier).state = SettlingTillTicket(
      transactionId: ticket.id,
      displayRef: _ticketDisplayRef(ticket),
      creatorName: creatorName,
      createdAt: parkedAt,
      branchId: settlingBranchId,
      ticketName: ticket.ticketName,
      ticketNote: ticket.note,
      seedItems: seedItems,
      ticketSnapshot: ticket,
    );

    final isMobileWidth = MediaQuery.sizeOf(context).width < 600;
    logHandoff(isMobileWidth ? 'close-mobile-checkout' : 'close-router-back');
    if (isMobileWidth) {
      unawaited(openMobileCheckoutForTransaction(context, ref, ticket));
    } else {
      locator<RouterService>().back();
    }
    return true;
  }

  /// Active lines of [transactionId] as soon as this device has any, or none
  /// after [timeout].
  ///
  /// Listens to the same stream the settling cart watches, so its sync
  /// subscription pulls the lines from whichever peer holds them, and the cart
  /// opens on a warm stream.
  Future<List<TransactionItem>> _awaitTicketLines({
    required String transactionId,
    required String? branchId,
    Duration timeout = const Duration(seconds: 5),
  }) {
    final arrived = Completer<List<TransactionItem>>();
    final sub = ref.listenManual(
      transactionItemsStreamProvider(
        transactionId: transactionId,
        branchId: branchId,
      ),
      (_, next) {
        final lines = next.asData?.value
            .where((i) => i.active != false)
            .toList();
        if (lines != null && lines.isNotEmpty && !arrived.isCompleted) {
          arrived.complete(lines);
        }
      },
      fireImmediately: true,
    );
    return arrived.future
        .timeout(timeout, onTimeout: () => const <TransactionItem>[])
        .whenComplete(sub.close);
  }

  /// Returns true when the prior settling ticket was re-parked (or already gone).
  Future<bool> _reparkSettlingTicket(SettlingTillTicket settling) async {
    try {
      final branchId =
          settling.branchId ?? ProxyService.box.getBranchId() ?? '';
      // Collect forces its snapshot to PENDING at hand-off, so it can be
      // trusted; a recovered snapshot is only as fresh as the cart row it came
      // from, so re-read before parking on it.
      var txn =
          (settling.recovered ? null : settling.ticketSnapshot) ??
          await _readTicketRow(settling.transactionId, branchId);
      // Nothing locally: ask the server once before concluding anything. A
      // ticket collected on another device may not have replicated here yet,
      // and this hand-off now refuses to proceed on an unresolved row — so
      // reading "not synced" as "not there" would block Collect outright.
      txn ??= await _readTicketRow(
        settling.transactionId,
        branchId,
        awaitRemote: true,
      );
      if (txn == null) {
        // Unresolved is not the same as gone: this lookup is branch-scoped and
        // local, and the re-read above means recovered sessions always reach
        // it. Reporting success here would clear the session and let the caller
        // collect the next ticket while this one stays PENDING and off the
        // list — the exact orphan this method exists to prevent. Fail like the
        // catch below so the hand-off aborts and the session survives.
        talker.warning(
          'Re-park previous settling ticket: ${settling.transactionId} did not '
          'resolve — settling kept, hand-off aborted.',
        );
        if (mounted) {
          showCustomSnackBarUtil(
            context,
            context.flipperL10n.ticketReturnToTillFailed,
            type: NotificationType.error,
          );
        }
        return false;
      }
      if ((txn.status ?? '').toLowerCase() == PENDING.toLowerCase()) {
        await ref
            .read(parkTransactionProvider.notifier)
            .park(
              ticketName: pendingSaleCartReparkTicketName(
                id: settling.transactionId,
                ticketName: settling.ticketName,
                customerName:
                    settling.ticketSnapshot?.customerName ?? txn.customerName,
                reference: settling.displayRef,
              ),
              ticketNote: settling.ticketNote ?? 'Sent to till for payment',
              transaction: txn,
              customerId: txn.customerId,
            );
      }
      // Parked, or confirmed to have left PENDING already: session finished.
      ref.read(settlingTillTicketProvider.notifier).state = null;
      clearPinnedPosCartTransactionIfWidget(
        ref,
        transactionId: settling.transactionId,
      );
      return true;
    } catch (e, st) {
      talker.error('Re-park previous settling ticket failed: $e', st);
      // Keep settling set so ticket A is not orphaned as PENDING off the list.
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketReturnToTillFailed,
          type: NotificationType.error,
        );
      }
      return false;
    }
  }

  Future<void> _emergencyReparkResumedTicket(ITransaction ticket) async {
    try {
      await ParkTransactionService.park(
        ticketName: pendingSaleCartReparkTicketName(
          id: ticket.id,
          ticketName: ticket.ticketName,
          customerName: ticket.customerName,
          reference: _ticketDisplayRef(ticket),
        ),
        ticketNote: ticket.note ?? 'Sent to till for payment',
        transaction: ticket,
        customerId: ticket.customerId,
      );
    } catch (e, st) {
      talker.error('Emergency re-park after aborted handoff failed: $e', st);
    }
  }

  /// Resume a parked ticket (target: under 3s before UI handoff).
  Future<bool> _resumeOrder(
    ITransaction ticket, {
    bool takeOver = false,
  }) async {
    try {
      final branchId = ProxyService.box.getBranchId() ?? ticket.branchId ?? '';
      final agentId = ProxyService.box.getUserId();
      if (branchId.isEmpty || agentId == null || agentId.isEmpty) {
        throw Exception('Missing branch or agent for resume');
      }

      await ResumeTransactionService.resume(
        ticket: ticket,
        branchId: branchId,
        agentId: agentId,
        takeOver: takeOver,
      );

      // Seed box/providers from the ticket's denormalized customer fields so
      // Pay + receipt print use this ticket's customer, not a prior cart's.
      await TransactionInitializationHelper.initializeCustomer(
        ref,
        ticket,
        replaceSession: true,
      );

      primePosCartForTransactionWidget(
        ref,
        isExpense: false,
        transaction: ticket,
      );

      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.invalidate(pendingTransactionStreamProvider(isExpense: false));
        if (branchId.isNotEmpty) {
          ref.invalidate(
            transactionItemsStreamProvider(
              transactionId: ticket.id,
              branchId: branchId,
            ),
          );
        }
      });

      return true;
    } catch (e, st) {
      talker.error('Resume failed: $e', st);
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(ctx.flipperL10n.ticketActionFailed),
            content: Text(
              e is TicketOpenElsewhereException
                  ? ctx.flipperL10n.ticketOpenOnAnotherDevice
                  : e is TicketAlreadyPaidException
                  ? ctx.flipperL10n.ticketAlreadyPaid
                  : e.toString(),
              style: const TextStyle(fontSize: 14),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(ctx.flipperL10n.ok),
              ),
            ],
          ),
        );
      }
      return false;
    }
  }

  /// Tickets with a Send to kitchen write in flight.
  final Set<String> _sendingToKitchenTicketIds = {};

  /// Puts [ticket] on the Kitchen Display (`kitchen_orders`). The ticket row
  /// is not written, so Collect / Resume and the badge are unaffected.
  Future<void> _sendTicketToKitchen(ITransaction ticket) async {
    if (_sendingToKitchenTicketIds.contains(ticket.id)) return;
    // Listed tickets come from a branch-scoped query, so every one carries
    // its branch; the session branch is only a fallback.
    final branchId = ticket.branchId ?? ref.read(kitchenBranchIdProvider);
    if (branchId == null || branchId.isEmpty) return;
    setState(() => _sendingToKitchenTicketIds.add(ticket.id));
    try {
      await ref
          .read(kitchenCapellaProvider)
          .sendTicketToKitchen(
            transactionId: ticket.id,
            branchId: branchId,
            sentBy: ProxyService.box.getUserId(),
          );
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketSentToKitchen,
        );
      }
    } catch (e, st) {
      talker.error('Send ticket ${ticket.id} to kitchen failed: $e', st);
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketSendToKitchenFailed,
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sendingToKitchenTicketIds.remove(ticket.id));
      }
    }
  }

  /// Tickets currently printing (Order Form or ticket bill), so the print
  /// control can show a spinner and block re-taps.
  final Set<String> _printingTicketIds = {};

  /// Tickets currently sending the order form PDF via WhatsApp.
  final Set<String> _sendingOrderFormWhatsAppTicketIds = {};

  /// Tickets whose order form was successfully sent on WhatsApp this session.
  final Set<String> _sentOrderFormWhatsAppTicketIds = {};

  /// Ticket Review + Handover workflow: prints an Order Form (item names +
  /// quantities only) once a ticket is reviewed, so stock staff can pick and
  /// hand over the physical goods. This is NOT a receipt — it never touches
  /// [TaxController], EBM/RRA, counters, or ticket status. The real fiscal
  /// receipt is generated later, at handover ([finalizeTicketHandover]).
  Future<void> _printReviewedTicketOrderForm(ITransaction ticket) {
    return _printTicketPdf(
      ticket,
      build: (items, l10n) =>
          buildOrderFormPdfBytes(ticket: ticket, items: items, l10n: l10n),
      filenamePrefix: 'order-form',
      failedMessage: context.flipperL10n.ticketPrintOrderFormFailed,
      logLabel: 'reviewed-ticket order form',
    );
  }

  /// Prints what is on any open ticket — customer details plus every line
  /// with its price — so staff can hand the customer a bill. Not a receipt:
  /// no EBM/RRA, counters or status change.
  Future<void> _printTicketBill(ITransaction ticket) {
    return _printTicketPdf(
      ticket,
      build: (items, l10n) =>
          buildTicketBillPdfBytes(ticket: ticket, items: items, l10n: l10n),
      filenamePrefix: 'ticket',
      failedMessage: context.flipperL10n.ticketPrintFailed,
      logLabel: 'ticket bill',
      // A ticket can reach this till before its lines do; a blank bill would
      // read as "nothing ordered".
      linesSyncingMessage: context.flipperL10n.ticketLinesSyncing,
      // Straight to the till's printer (built-in first); picker as fallback.
      autoPrint: true,
    );
  }

  Future<void> _printTicketPdf(
    ITransaction ticket, {
    required Future<Uint8List> Function(
      List<TransactionItem> items,
      FlipperAppLocalizations l10n,
    )
    build,
    required String filenamePrefix,
    required String failedMessage,
    required String logLabel,
    String? linesSyncingMessage,
    bool autoPrint = false,
  }) async {
    if (_printingTicketIds.contains(ticket.id)) return;
    setState(() => _printingTicketIds.add(ticket.id));
    final l10n = context.flipperL10n;
    try {
      final branchId = ticket.branchId ?? ProxyService.box.getBranchId() ?? '';
      final items = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            transactionId: ticket.id,
            branchId: branchId,
            active: true,
          );
      if (!mounted) return;
      if (items.isEmpty && linesSyncingMessage != null) {
        showCustomSnackBarUtil(
          context,
          linesSyncingMessage,
          type: NotificationType.warning,
        );
        return;
      }
      final bytes = await build(items, l10n);
      if (!mounted) return;
      final filename = '$filenamePrefix-${_ticketDisplayRef(ticket)}.pdf';
      // This State's context, not the list item builder's.
      await presentTicketPdf(
        context,
        bytes: bytes,
        ticket: ticket,
        items: items,
        filename: filename,
        autoPrint: autoPrint,
        notSentMessage: l10n.ticketPrintNotSent,
      );
    } catch (e, st) {
      talker.error('Print $logLabel failed: $e', st);
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          failedMessage,
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _printingTicketIds.remove(ticket.id));
      }
    }
  }

  /// Sends the order form PDF to the chosen staff member via WhatsApp.
  Future<void> _sendOrderFormWhatsAppTo(
    HandoverStaffMember recipient,
    ITransaction ticket,
  ) async {
    if (_sendingOrderFormWhatsAppTicketIds.contains(ticket.id)) return;

    setState(() => _sendingOrderFormWhatsAppTicketIds.add(ticket.id));
    final l10n = context.flipperL10n;
    try {
      final branchId = ticket.branchId ?? ProxyService.box.getBranchId() ?? '';
      final items = await ProxyService.getStrategy(Strategy.capella)
          .transactionItems(
            transactionId: ticket.id,
            branchId: branchId,
            active: true,
          );
      final bytes = await buildOrderFormPdfBytes(
        ticket: ticket,
        items: items,
        l10n: l10n,
      );
      final refLabel = _ticketDisplayRef(ticket);
      final customer =
          (ticket.customerName ?? ticket.ticketName ?? l10n.ticketWalkIn)
              .trim();
      final caption = l10n.ticketOrderFormCaption(
        refLabel,
        customer.isEmpty ? l10n.ticketWalkIn : customer,
      );

      final dataConnectorUrl = await resolveOrderFormDataConnectorUrl();
      if (dataConnectorUrl == null || dataConnectorUrl.trim().isEmpty) {
        throw OrderFormWhatsAppException(
          FlipperL10n.current.ticketWhatsAppNotConfigured,
        );
      }
      final client = await createOrderFormWhatsAppClient(
        // The ticket's branch, even if the user switched branches meanwhile.
        branchId: branchId.isEmpty ? null : branchId,
        dataConnectorUrl: dataConnectorUrl,
      );
      await client.sendDocument(
        phone: recipient.phoneNumber,
        pdfBytes: bytes,
        filename: 'order-form-$refLabel.pdf',
        caption: caption,
      );

      if (!mounted) return;
      setState(() {
        _sentOrderFormWhatsAppTicketIds.add(ticket.id);
        _whatsAppPickerTicket = null;
      });
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.ticketOrderFormSentWhatsApp(recipient.displayName),
        type: NotificationType.success,
      );
    } on OrderFormWhatsAppException catch (e) {
      talker.error('Order form WhatsApp send failed: $e');
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          e.message,
          type: NotificationType.error,
        );
      }
    } catch (e, st) {
      talker.error('Order form WhatsApp send failed: $e', st);
      if (mounted) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketOrderFormWhatsAppFailed,
          type: NotificationType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sendingOrderFormWhatsAppTicketIds.remove(ticket.id));
      }
    }
  }

  /// Ticket Review + Handover workflow: stock manager confirms the item
  /// physically left stock.
  ///
  /// Uses the screen's own [State.context], not the row's: completing the
  /// ticket removes its row while the receipt still has to print.
  Future<void> _recordHandover(ITransaction ticket) async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          barrierColor: PosTokens.ink1.withValues(alpha: 0.58),
          builder: (ctx) => _RecordHandoverDialog(ticket: ticket),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    void say(String message, NotificationType type) {
      if (!mounted) return;
      showCustomSnackBarUtil(context, message, type: type);
    }

    final l10n = context.flipperL10n;
    final userId = ProxyService.box.getUserId() ?? '';
    try {
      // When off, the sale was already finalized at Pay.
      if (!_ticketReviewWorkflowEnabled) {
        await ref
            .read(ticketHandoverProvider)
            .record(transactionId: ticket.id, handoverByUserId: userId);
        say(l10n.ticketHandoverRecorded, NotificationType.success);
        return;
      }
      final stockTaken = await ref
          .read(ticketHandoverProvider)
          .finalize(
            context: context,
            ticket: ticket,
            handoverByUserId: userId,
            onCompleted: () => say(
              l10n.ticketHandoverRecordedReceipt,
              NotificationType.success,
            ),
          );
      if (!stockTaken)
        say(l10n.ticketHandoverStockNotTaken, NotificationType.error);
    } on TicketHandoverNotRecordedException catch (e, st) {
      talker.error('Record handover: $e', st);
      say(l10n.ticketHandoverNotCompleted, NotificationType.error);
    } catch (e, st) {
      talker.error('Record handover failed: $e', st);
      say(l10n.ticketHandoverFinalizeFailed, NotificationType.error);
    }
  }

  /// Delete a ticket with confirmation and loading
  Future<void> _deleteTicket(ITransaction ticket) async {
    if (!(await canDeleteTicket(ticket))) {
      final reviewBlocked = isTicketDeleteBlockedByReviewWorkflow(
        ticket.status,
      );
      await _dialogService.showCustomDialog(
        variant: DialogType.info,
        title: context.flipperL10n.error,
        description: reviewBlocked
            ? ticketDeleteBlockedByReviewMessage(ticket.status)
            : context.flipperL10n.ticketHasPartialPayments,
        data: {'status': InfoDialogStatus.error},
      );
      return;
    }

    bool confirmed = false;
    if (mounted) {
      confirmed =
          await showDialog<bool>(
            context: context,
            barrierColor: PosTokens.ink1.withValues(alpha: 0.58),
            builder: (ctx) => _DeleteTicketDialog(ticket: ticket),
          ) ??
          false;
    }
    if (!confirmed) return;

    setState(() => _isDeleting = true);

    try {
      // Use smart deletion that works across Capella and CloudSync
      final success = await ticket.deleteSmart();
      if (success) {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketDeleted,
          type: NotificationType.success,
        );
      } else {
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.ticketDeleteFailed,
          type: NotificationType.error,
        );
      }
    } catch (e, st) {
      talker.error('Delete failed: $e', st);
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.ticketDeleteFailedShort,
        type: NotificationType.error,
      );
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  /// No tickets placeholder (QuickBooks style: clean & friendly)
  Widget _buildNoTickets(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.receipt_long_outlined, size: 60, color: Colors.grey[400]),
          const SizedBox(height: 12),
          Text(
            context.flipperL10n.ticketsNoOpen,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey,
            ),
          ),
          Text(
            context.flipperL10n.ticketsCreateToStart,
            style: GoogleFonts.outfit(fontSize: 14, color: Colors.grey[600]),
          ),
        ],
      ),
    );
  }

  /// Empty state for no search results vs no tickets at all
  Widget _buildEmptySearchOrNoTickets(BuildContext context, bool hasNoTickets) {
    if (hasNoTickets) {
      return _buildNoTickets(context);
    }
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off, size: 60, color: Colors.grey[400]),
          const SizedBox(height: 12),
          Text(
            context.flipperL10n.ticketsNoSearchMatch,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.grey,
            ),
          ),
          Text(
            context.flipperL10n.ticketsTryDifferentSearch,
            style: GoogleFonts.outfit(fontSize: 14, color: Colors.grey[600]),
          ),
        ],
      ),
    );
  }

  /// Error state with retry suggestion
  Widget _buildErrorState(String error) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 40, color: Colors.red[400]),
          const SizedBox(height: 8),
          Text(
            context.flipperL10n.ticketSomethingWentWrong,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Text(
              error,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
          ),
          ElevatedButton(
            onPressed: () => setState(() {}),
            child: Text(context.flipperL10n.ticketTryAgain),
          ),
        ],
      ),
    );
  }
}

class _RecordHandoverDialog extends StatelessWidget {
  const _RecordHandoverDialog({required this.ticket});

  final ITransaction ticket;

  static const Color _handoverTeal = Color(0xFF0D9488);
  static const Color _handoverTint = Color(0xFFE0F2F1);
  static const Color _handoverInk = Color(0xFF115E59);

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final displayRef = _ticketDisplayRef(ticket);
    final customer =
        (ticket.customerName ?? ticket.ticketName ?? l10n.ticketWalkIn).trim();
    final total = (ticket.subTotal ?? 0).toCurrencyFormatted();
    final media = MediaQuery.sizeOf(context);
    final maxWidth = media.width < 460 ? media.width - 48 : 420.0;
    final reviewWorkflowOn = ProxyService.settings.enableTicketReviewWorkflow;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      elevation: 0,
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: PosTokens.line),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33103240),
                offset: Offset(0, 24),
                blurRadius: 48,
                spreadRadius: -18,
              ),
              BoxShadow(
                color: Color(0x14103240),
                offset: Offset(0, 8),
                blurRadius: 18,
                spreadRadius: -8,
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: _handoverTint,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.inventory_2_outlined,
                        color: _handoverTeal,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.ticketCompleteHandoverTitle,
                            style: GoogleFonts.outfit(
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              color: PosTokens.ink1,
                              height: 1.12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            reviewWorkflowOn
                                ? l10n.ticketHandoverIssueReceiptBody
                                : l10n.ticketHandoverConfirmLeftStock,
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              height: 1.35,
                              color: PosTokens.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: PosTokens.surface2,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: PosTokens.line),
                  ),
                  child: Column(
                    children: [
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.ticketGeneric,
                        value: '#$displayRef',
                      ),
                      const SizedBox(height: 10),
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.customer,
                        value: customer.isEmpty
                            ? context.flipperL10n.ticketWalkIn
                            : customer,
                      ),
                      const SizedBox(height: 10),
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.ticketTotal,
                        value: total,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: _handoverTint,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFF99F6E4)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        size: 20,
                        color: _handoverTeal,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          reviewWorkflowOn
                              ? l10n.ticketHandoverStockDeductedInfo
                              : l10n.ticketHandoverRecordsInfo,
                          style: GoogleFonts.outfit(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _handoverInk,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: PosTokens.ink1,
                          side: const BorderSide(color: PosTokens.lineStrong),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          minimumSize: const Size.fromHeight(50),
                        ),
                        child: Text(
                          context.flipperL10n.cancel,
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => Navigator.of(context).pop(true),
                        icon: const Icon(Icons.check_rounded, size: 19),
                        label: Text(
                          context.flipperL10n.confirm,
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: _handoverTeal,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          minimumSize: const Size.fromHeight(50),
                          elevation: 0,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DeleteTicketDialog extends StatelessWidget {
  const _DeleteTicketDialog({required this.ticket});

  final ITransaction ticket;

  @override
  Widget build(BuildContext context) {
    final displayRef = _ticketDisplayRef(ticket);
    final customer =
        (ticket.customerName ??
                ticket.ticketName ??
                context.flipperL10n.ticketWalkIn)
            .trim();
    final total = (ticket.subTotal ?? 0).toCurrencyFormatted();
    final media = MediaQuery.sizeOf(context);
    final maxWidth = media.width < 460 ? media.width - 48 : 420.0;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      elevation: 0,
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: PosTokens.line),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33103240),
                offset: Offset(0, 24),
                blurRadius: 48,
                spreadRadius: -18,
              ),
              BoxShadow(
                color: Color(0x14103240),
                offset: Offset(0, 8),
                blurRadius: 18,
                spreadRadius: -8,
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: PosTokens.lossTint,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.delete_outline,
                        color: PosTokens.lossInk,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.flipperL10n.ticketDeleteQuestion,
                            style: GoogleFonts.outfit(
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              color: PosTokens.ink1,
                              height: 1.12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            context.flipperL10n.ticketDeleteRemovesHistory,
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              height: 1.35,
                              color: PosTokens.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: PosTokens.surface2,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: PosTokens.line),
                  ),
                  child: Column(
                    children: [
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.ticketGeneric,
                        value: '#$displayRef',
                      ),
                      const SizedBox(height: 10),
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.customer,
                        value: customer.isEmpty
                            ? context.flipperL10n.ticketWalkIn
                            : customer,
                      ),
                      const SizedBox(height: 10),
                      _DeleteTicketDetailRow(
                        label: context.flipperL10n.ticketTotal,
                        value: total,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFED7AA)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 20,
                        color: Color(0xFFC2410C),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          context.flipperL10n.ticketActionCannotBeUndone,
                          style: GoogleFonts.outfit(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF9A3412),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: PosTokens.ink1,
                          side: const BorderSide(color: PosTokens.lineStrong),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          minimumSize: const Size.fromHeight(50),
                        ),
                        child: Text(
                          context.flipperL10n.cancel,
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => Navigator.of(context).pop(true),
                        icon: const Icon(Icons.delete_outline, size: 19),
                        label: Text(
                          context.flipperL10n.delete,
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: PosTokens.loss,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          minimumSize: const Size.fromHeight(50),
                          elevation: 0,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DeleteTicketDetailRow extends StatelessWidget {
  const _DeleteTicketDetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: GoogleFonts.outfit(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: PosTokens.ink3,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: PosTokens.ink1,
            ),
          ),
        ),
      ],
    );
  }
}

class _TicketListEntry {
  const _TicketListEntry._({
    required this.isHeader,
    this.sectionTitle,
    this.accentColor,
    this.sectionCount,
    this.ticket,
  });

  factory _TicketListEntry.header({
    required String title,
    required Color accentColor,
    required int count,
  }) {
    return _TicketListEntry._(
      isHeader: true,
      sectionTitle: title,
      accentColor: accentColor,
      sectionCount: count,
    );
  }

  factory _TicketListEntry.ticket(ITransaction ticket) {
    return _TicketListEntry._(isHeader: false, ticket: ticket);
  }

  final bool isHeader;
  final String? sectionTitle;
  final Color? accentColor;
  final int? sectionCount;
  final ITransaction? ticket;
}

class TicketCard extends StatelessWidget {
  final ITransaction ticket;
  final bool isSelected;
  final bool isWhatsAppPickerActive;
  final double paidAmount;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final ValueChanged<bool> onSelectionChanged;
  final bool showCollect;
  final VoidCallback? onCollect;

  /// Ticket Review + Handover workflow: replaces [showResume] when on — runs
  /// QuickSellingView Pay completion or handover finalize from the list.
  final bool showComplete;
  final VoidCallback? onComplete;
  final bool showResume;
  final bool isCollecting;

  /// Ticket Review + Handover workflow: shows the "Record handover" action
  /// when true (only meaningful while `ticket.status == AWAITING_HANDOVER`;
  /// gate this on `AppFeature.StockHandover` access at the call site).
  final bool showRecordHandover;
  final VoidCallback? onRecordHandover;

  /// Ticket Review + Handover workflow: shows the review action when true
  /// (only meaningful while `ticket.status == PENDING_REVIEW`). Used by the
  /// Review Queue screen — typically opens details; approve lives in the
  /// review sheet so reviewers check line items/payments first.
  final bool showMarkReviewed;
  final VoidCallback? onMarkReviewed;

  /// Label for [showMarkReviewed] (default "Mark as reviewed"). Review Queue
  /// uses "Review details" because approve is confirmed inside the sheet.
  /// Defaults to the localized "Mark as reviewed".
  final String? markReviewedLabel;

  /// Ticket Review + Handover workflow: tapping the "Print Order Form" step
  /// of the Reviewed stepper prints an Order Form (item names + quantities,
  /// not a receipt) so stock can be released. Only rendered while
  /// `ticket.status == AWAITING_HANDOVER`; shown to any viewer (not gated on
  /// Stock Handover access) since it does not finalize or record the
  /// handover.
  final VoidCallback? onPrintOrderForm;

  /// Prints what is on the ticket (customer details + priced lines). Null
  /// hides the control — reviewed tickets print from the stepper instead.
  final VoidCallback? onPrint;

  /// Shows a spinner on the "Print Order Form" step while a print is in
  /// flight. Also disables [onPrint] while a ticket bill prints.
  final bool isPrintingOrderForm;

  /// Ticket Review + Handover workflow: send the order form PDF to stock
  /// staff on WhatsApp (third stepper node).
  final VoidCallback? onSendOrderFormWhatsApp;

  /// Spinner on the WhatsApp step while a send is in flight.
  final bool isSendingOrderFormWhatsApp;

  /// True after a successful WhatsApp send this session (marks step done).
  final bool orderFormWhatsAppSent;

  /// When false, hides the selection checkbox and delete button so users
  /// without ticket-management rights (e.g. review-only or handover-only
  /// staff) get a read-only ticket row. Gate this on
  /// `canCollectPosPaymentProvider` (`AppFeature.Tickets` write) at the call
  /// site — the same population allowed to collect/complete tickets.
  final bool canManage;

  /// Where this ticket is on the Kitchen Display — or [KitchenStage.served]
  /// when the kitchen served it in the last day; null when never sent. Display
  /// only, independent of [ITransaction.status].
  final KitchenStage? kitchenStage;

  /// Shows "Send to kitchen" (or "Send again" once served) when non-null.
  final VoidCallback? onSendToKitchen;
  final bool isSendingToKitchen;

  /// Phone layout: amount-first header, wrapping pills, one full-width
  /// primary action and a "more" sheet in place of the checkbox and the
  /// small corner buttons. Wider screens keep the original card.
  final bool compact;

  /// Compact cards select on long-press (there is no checkbox).
  final VoidCallback? onLongPress;

  /// Whether this row is a resumed ticket open in a cart, and whose. A
  /// resumed ticket is PENDING, so without this it reads as a generic status.
  final ResumedTicketPlace resumedPlace;

  /// Replaces "Collect" on the collect button — "Go to cart" / "Take over" for
  /// a resumed ticket. The busy label stays "Collecting…".
  final String? collectLabel;
  const TicketCard({
    super.key,
    required this.ticket,
    required this.isSelected,
    this.isWhatsAppPickerActive = false,
    required this.paidAmount,
    required this.onTap,
    required this.onDelete,
    required this.onSelectionChanged,
    this.showCollect = false,
    this.onCollect,
    this.showComplete = false,
    this.onComplete,
    this.showResume = true,
    this.isCollecting = false,
    this.showRecordHandover = false,
    this.onRecordHandover,
    this.showMarkReviewed = false,
    this.onMarkReviewed,
    this.markReviewedLabel,
    this.onPrintOrderForm,
    this.onPrint,
    this.isPrintingOrderForm = false,
    this.onSendOrderFormWhatsApp,
    this.isSendingOrderFormWhatsApp = false,
    this.orderFormWhatsAppSent = false,
    this.canManage = true,
    this.kitchenStage,
    this.onSendToKitchen,
    this.isSendingToKitchen = false,
    this.compact = false,
    this.onLongPress,
    this.resumedPlace = ResumedTicketPlace.queued,
    this.collectLabel,
  });

  Widget _kitchenRow(BuildContext context) {
    final l10n = context.flipperL10n;
    final stage = kitchenStage;
    if (stage == KitchenStage.served) {
      // Food is out: this ticket is now the cashier's to collect.
      return Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            key: ValueKey('kitchen_served_tag_${ticket.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  size: 13,
                  color: _kRegularGreen,
                ),
                const SizedBox(width: 6),
                Text(
                  l10n.ticketServedReadyForPayment,
                  style: GoogleFonts.outfit(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: _kRegularGreen,
                  ),
                ),
              ],
            ),
          ),
          if (onSendToKitchen != null)
            _sendToKitchenButton(l10n.ticketSendAgain),
        ],
      );
    }
    if (stage != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: stage.color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.restaurant_rounded, size: 13, color: stage.color),
            const SizedBox(width: 6),
            Text(
              l10n.ticketInKitchenStage(stage.labelOf(l10n)),
              style: GoogleFonts.outfit(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: stage.color,
              ),
            ),
          ],
        ),
      );
    }
    return _sendToKitchenButton(l10n.ticketSendToKitchen);
  }

  Widget _sendToKitchenButton(String label) {
    return OutlinedButton.icon(
      key: ValueKey('send_to_kitchen_${ticket.id}'),
      onPressed: isSendingToKitchen ? null : onSendToKitchen,
      icon: isSendingToKitchen
          ? const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.restaurant_rounded, size: 14),
      label: Text(
        label,
        style: GoogleFonts.outfit(fontSize: 12, fontWeight: FontWeight.w600),
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  Color _leftAccent() {
    if (ticket.isLoan != true) return _kAccentBlue;
    return _isLayawayTicket(ticket) ? _kLayawayTeal : _kLoanPurple;
  }

  Widget _typePill(BuildContext context) {
    if (ticket.isLoan != true) return const SizedBox.shrink();
    final layaway = _isLayawayTicket(ticket);
    final fg = layaway ? _kLayawayTeal : _kLoanPurple;
    final bg = layaway ? const Color(0xFFE0F2F1) : const Color(0xFFF3E5F5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        layaway
            ? context.flipperL10n.ticketLayaway
            : context.flipperL10n.ticketLoan,
        style: GoogleFonts.outfit(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) return _buildCompact(context);
    final phone =
        (ticket.customerPhone ?? ticket.currentSaleCustomerPhoneNumber ?? '')
            .trim();
    final displayName =
        (ticket.customerName ??
                ticket.ticketName ??
                context.flipperL10n.ticketWalkIn)
            .trim();

    final total = ticket.subTotal ?? 0.0;
    final paid = paidAmount;
    final remaining = (total - paid);
    final remClamped = remaining < 0 ? 0.0 : remaining;

    final (statusLabel, statusFg, statusBg) = _statusStyle(
      context,
      paid: paid,
      remaining: remClamped,
    );

    final progress = total <= 0 ? 0.0 : (paid / total).clamp(0.0, 1.0);
    final fullyPaid = total > 0 && (remClamped <= 0 || progress >= 1.0 - 1e-9);
    final progressColor = fullyPaid ? _kRegularGreen : _kProgressOrange;
    final deleteBlockedByReview = isTicketDeleteBlockedByReviewWorkflow(
      ticket.status,
    );

    const whatsAppPickerGreen = Color(0xFF16A34A);
    final cardBg = isWhatsAppPickerActive
        ? const Color(0xFFF0FDF4)
        : isSelected
        ? const Color(0xFFE8F1FF)
        : Colors.white;
    final cardBorder = isWhatsAppPickerActive
        ? whatsAppPickerGreen
        : isSelected
        ? _kAccentBlue
        : Colors.grey[300]!;
    final cardBorderWidth = isWhatsAppPickerActive || isSelected ? 1.5 : 1.0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: cardBorder, width: cardBorderWidth),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(width: 4, color: _leftAccent()),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 12, 12, 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              if (canManage)
                                Checkbox(
                                  value: isSelected,
                                  onChanged: (v) =>
                                      onSelectionChanged(v ?? false),
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  visualDensity: VisualDensity.compact,
                                ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  context.flipperL10n.ticketNumberRef(
                                    _ticketDisplayRef(ticket),
                                  ),
                                  style: GoogleFonts.outfit(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: Colors.black87,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (ticket.isLoan == true) ...[
                                const SizedBox(width: 4),
                                _typePill(context),
                              ],
                              const SizedBox(width: 6),
                              Flexible(
                                child:
                                    (ticket.status ?? '') == AWAITING_HANDOVER
                                    ? _ReviewToOrderFormStepper(
                                        onPrintOrderForm: onPrintOrderForm,
                                        isPrinting: isPrintingOrderForm,
                                        onSendWhatsApp: onSendOrderFormWhatsApp,
                                        isSendingWhatsApp:
                                            isSendingOrderFormWhatsApp,
                                        whatsAppSent: orderFormWhatsAppSent,
                                      )
                                    : Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: statusBg,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                        child: Text(
                                          statusLabel,
                                          style: GoogleFonts.outfit(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: statusFg,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                              ),
                            ],
                          ),
                          if (ticket.ticketName != null &&
                              ticket.ticketName!.trim().isNotEmpty &&
                              ticket.customerName != null &&
                              ticket.ticketName!.trim() !=
                                  ticket.customerName!.trim()) ...[
                            const SizedBox(height: 6),
                            Text(
                              ticket.ticketName!,
                              style: GoogleFonts.outfit(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: Colors.grey[700],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                          if (ticket.note != null &&
                              ticket.note!.trim().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.note_alt_outlined,
                                  size: 14,
                                  color: Colors.grey[600],
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    ticket.note!,
                                    style: GoogleFonts.outfit(
                                      fontSize: 12,
                                      color: Colors.grey[800],
                                      height: 1.35,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (kitchenStage != null ||
                              onSendToKitchen != null) ...[
                            const SizedBox(height: 8),
                            _kitchenRow(context),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor: _leftAccent(),
                                child: Text(
                                  _customerInitials(ticket),
                                  style: GoogleFonts.outfit(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  displayName,
                                  style: GoogleFonts.outfit(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: _kAccentBlue,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (phone.isNotEmpty)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.phone,
                                      size: 15,
                                      color: Colors.grey[600],
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      phone,
                                      style: GoogleFonts.outfit(
                                        fontSize: 12,
                                        color: Colors.grey[700],
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: _moneyCol(
                                  context.flipperL10n.ticketTotal.toUpperCase(),
                                  (ticket.subTotal ?? 0).toCurrencyFormatted(),
                                  valueColor: Colors.black87,
                                  emphasize: true,
                                ),
                              ),
                              Expanded(
                                child: _moneyCol(
                                  context.flipperL10n.ticketStatusPaid
                                      .toUpperCase(),
                                  paid.toCurrencyFormatted(),
                                  valueColor: paid > 0
                                      ? const Color(0xFF2E7D32)
                                      : Colors.grey.shade400,
                                  emphasize: paid > 0,
                                ),
                              ),
                              Expanded(
                                child: _moneyCol(
                                  context.flipperL10n.ticketRemaining
                                      .toUpperCase(),
                                  remClamped.toCurrencyFormatted(),
                                  valueColor: remClamped > 0
                                      ? const Color(0xFFC62828)
                                      : Colors.grey.shade400,
                                  emphasize: remClamped > 0,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: progress.isNaN ? 0 : progress,
                              minHeight: 6,
                              backgroundColor: Colors.grey[200],
                              valueColor: AlwaysStoppedAnimation<Color>(
                                progressColor,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  context.flipperL10n.ticketCreatedOn(
                                    _formatDate(ticket.createdAt),
                                  ),
                                  style: GoogleFonts.outfit(
                                    fontSize: 11,
                                    color: Colors.grey[600],
                                  ),
                                ),
                              ),
                              if ((ticket.status ?? '') == PENDING_REVIEW &&
                                  showMarkReviewed &&
                                  onMarkReviewed != null) ...[
                                TextButton(
                                  onPressed: onMarkReviewed,
                                  style: TextButton.styleFrom(
                                    backgroundColor: const Color(0xFF7C3AED),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  child: Text(
                                    markReviewedLabel ??
                                        context
                                            .flipperL10n
                                            .ticketMarkAsReviewed,
                                    style: GoogleFonts.outfit(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ] else if ((ticket.status ?? '') ==
                                      AWAITING_HANDOVER &&
                                  showRecordHandover &&
                                  onRecordHandover != null) ...[
                                TextButton(
                                  onPressed: onRecordHandover,
                                  style: TextButton.styleFrom(
                                    backgroundColor: const Color(0xFF0D9488),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  child: Text(
                                    context.flipperL10n.ticketRecordHandover,
                                    style: GoogleFonts.outfit(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ] else if (showCollect && onCollect != null) ...[
                                TextButton(
                                  onPressed: isCollecting ? null : onCollect,
                                  style: TextButton.styleFrom(
                                    backgroundColor: _kCollectBlue,
                                    foregroundColor: Colors.white,
                                    disabledBackgroundColor: _kCollectBlue
                                        .withValues(alpha: 0.7),
                                    disabledForegroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  child: isCollecting
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const SizedBox(
                                              width: 12,
                                              height: 12,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                valueColor:
                                                    AlwaysStoppedAnimation<
                                                      Color
                                                    >(Colors.white),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              context
                                                  .flipperL10n
                                                  .ticketCollecting,
                                              style: GoogleFonts.outfit(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        )
                                      : Text(
                                          collectLabel ??
                                              context.flipperL10n.ticketCollect,
                                          style: GoogleFonts.outfit(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                ),
                                const SizedBox(width: 8),
                              ] else if (showComplete &&
                                  onComplete != null) ...[
                                TextButton(
                                  onPressed: isCollecting ? null : onComplete,
                                  style: TextButton.styleFrom(
                                    backgroundColor: _kRegularGreen,
                                    foregroundColor: Colors.white,
                                    disabledBackgroundColor: _kRegularGreen
                                        .withValues(alpha: 0.7),
                                    disabledForegroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  child: isCollecting
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const SizedBox(
                                              width: 12,
                                              height: 12,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                valueColor:
                                                    AlwaysStoppedAnimation<
                                                      Color
                                                    >(Colors.white),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              context
                                                  .flipperL10n
                                                  .ticketCompleting,
                                              style: GoogleFonts.outfit(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        )
                                      : Text(
                                          context.flipperL10n.ticketComplete,
                                          style: GoogleFonts.outfit(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                ),
                                const SizedBox(width: 8),
                              ] else if (showResume) ...[
                                _squareIconBtn(
                                  icon: Icons.play_arrow,
                                  color: _kAccentBlue,
                                  onPressed: onTap,
                                  tooltip:
                                      context.flipperL10n.ticketResumeOrder,
                                ),
                                const SizedBox(width: 8),
                              ],
                              if (onPrint != null) ...[
                                _squareIconBtn(
                                  icon: Icons.print_outlined,
                                  color: _kAccentBlue,
                                  onPressed: isPrintingOrderForm
                                      ? null
                                      : onPrint,
                                  tooltip: context.flipperL10n.ticketPrint,
                                  key: ValueKey('ticket_print_${ticket.id}'),
                                ),
                                const SizedBox(width: 8),
                              ],
                              if (canManage && !deleteBlockedByReview)
                                _squareIconBtn(
                                  icon: Icons.delete_outline,
                                  color: Colors.red[700]!,
                                  onPressed: onDelete,
                                  tooltip:
                                      context.flipperL10n.ticketDeleteTitle,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The one action a compact card leads with — same precedence as the
  /// button chain on the wide card.
  _TicketPrimaryAction? _primaryAction(BuildContext context) {
    final l10n = context.flipperL10n;
    final status = ticket.status ?? '';
    if (status == PENDING_REVIEW &&
        showMarkReviewed &&
        onMarkReviewed != null) {
      return _TicketPrimaryAction(
        label: markReviewedLabel ?? l10n.ticketMarkAsReviewed,
        color: const Color(0xFF7C3AED),
        onPressed: onMarkReviewed,
      );
    }
    if (status == AWAITING_HANDOVER &&
        showRecordHandover &&
        onRecordHandover != null) {
      return _TicketPrimaryAction(
        label: l10n.ticketRecordHandover,
        color: const Color(0xFF0D9488),
        onPressed: onRecordHandover,
      );
    }
    if (showCollect && onCollect != null) {
      return _TicketPrimaryAction(
        label: isCollecting
            ? l10n.ticketCollecting
            : (collectLabel ?? l10n.ticketCollect),
        color: _kCollectBlue,
        onPressed: isCollecting ? null : onCollect,
        busy: isCollecting,
      );
    }
    if (showComplete && onComplete != null) {
      return _TicketPrimaryAction(
        label: isCollecting ? l10n.ticketCompleting : l10n.ticketComplete,
        color: _kRegularGreen,
        onPressed: isCollecting ? null : onComplete,
        busy: isCollecting,
      );
    }
    if (showResume) {
      return _TicketPrimaryAction(
        label: l10n.ticketResumeOrder,
        color: _kAccentBlue,
        onPressed: onTap,
        icon: Icons.play_arrow_rounded,
      );
    }
    return null;
  }

  Future<void> _showMoreSheet(
    BuildContext context, {
    required bool canDelete,
    required bool canSelect,
  }) {
    final l10n = context.flipperL10n;
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: PosTokens.surface,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onPrint != null)
              ListTile(
                key: ValueKey('ticket_more_print_${ticket.id}'),
                enabled: !isPrintingOrderForm,
                leading: const Icon(
                  Icons.print_outlined,
                  color: PosTokens.blue,
                ),
                title: Text(l10n.ticketPrint),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onPrint!();
                },
              ),
            if (canSelect)
              ListTile(
                key: ValueKey('ticket_more_select_${ticket.id}'),
                leading: Icon(
                  isSelected
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  color: PosTokens.blue,
                ),
                title: Text(l10n.ticketSelect),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onSelectionChanged(!isSelected);
                },
              ),
            if (canDelete)
              ListTile(
                key: ValueKey('ticket_more_delete_${ticket.id}'),
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: PosTokens.lossInk,
                ),
                title: Text(
                  l10n.ticketDeleteTitle,
                  style: const TextStyle(color: PosTokens.lossInk),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onDelete();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _pill(String label, {required Color fg, required Color bg}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: GoogleFonts.outfit(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildCompact(BuildContext context) {
    final l10n = context.flipperL10n;
    final phone =
        (ticket.customerPhone ?? ticket.currentSaleCustomerPhoneNumber ?? '')
            .trim();
    final displayName =
        (ticket.customerName ?? ticket.ticketName ?? l10n.ticketWalkIn).trim();
    final status = ticket.status ?? '';
    final total = ticket.subTotal ?? 0.0;
    final paid = paidAmount;
    final remaining = math.max(0.0, total - paid);
    final fullyPaid = total > 0 && remaining <= 0;
    final progress = total <= 0 ? 0.0 : (paid / total).clamp(0.0, 1.0);
    final (statusLabel, statusFg, statusBg) = _statusStyle(
      context,
      paid: paid,
      remaining: remaining,
    );
    final primary = _primaryAction(context);
    final canDelete =
        canManage && !isTicketDeleteBlockedByReviewWorkflow(ticket.status);
    final accent = _leftAccent();
    final subtitle = [
      l10n.ticketNumberRef(_ticketDisplayRef(ticket)),
      _formatDate(ticket.createdAt),
    ].join(' · ');
    final ticketName = ticket.ticketName?.trim() ?? '';
    final showTicketName =
        ticketName.isNotEmpty &&
        ticket.customerName != null &&
        ticketName != ticket.customerName!.trim();
    final note = ticket.note?.trim() ?? '';

    final cardBg = isWhatsAppPickerActive
        ? const Color(0xFFF0FDF4)
        : isSelected
        ? PosTokens.blueTint
        : PosTokens.surface;
    final cardBorder = isWhatsAppPickerActive
        ? PosTokens.gain
        : isSelected
        ? PosTokens.blue
        : PosTokens.line;

    return Material(
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: cardBorder,
          width: isSelected || isWhatsAppPickerActive ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 21,
                    backgroundColor: isSelected ? PosTokens.blue : accent,
                    child: isSelected
                        ? const Icon(
                            Icons.check_rounded,
                            color: Colors.white,
                            size: 22,
                          )
                        : Text(
                            _customerInitials(ticket),
                            style: GoogleFonts.outfit(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.outfit(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: PosTokens.ink1,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (phone.isNotEmpty)
                          Text(
                            phone,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.outfit(
                              fontSize: 13,
                              color: PosTokens.ink2,
                            ),
                          ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.outfit(
                            fontSize: 12,
                            color: PosTokens.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        (fullyPaid ? total : remaining).toCurrencyFormatted(),
                        style: GoogleFonts.outfit(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: fullyPaid ? PosTokens.gainInk : PosTokens.ink1,
                        ),
                      ),
                      Text(
                        fullyPaid
                            ? l10n.ticketStatusPaid
                            : l10n.ticketRemaining,
                        style: GoogleFonts.outfit(
                          fontSize: 12,
                          color: fullyPaid ? PosTokens.gainInk : PosTokens.ink3,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (showTicketName || note.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  [
                    if (showTicketName) ticketName,
                    if (note.isNotEmpty) note,
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    color: PosTokens.ink2,
                    height: 1.35,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (status != AWAITING_HANDOVER)
                    _pill(statusLabel, fg: statusFg, bg: statusBg),
                  if (ticket.isLoan == true) _typePill(context),
                  if (kitchenStage != null || onSendToKitchen != null)
                    _kitchenRow(context),
                ],
              ),
              if (status == AWAITING_HANDOVER) ...[
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: _ReviewToOrderFormStepper(
                    onPrintOrderForm: onPrintOrderForm,
                    isPrinting: isPrintingOrderForm,
                    onSendWhatsApp: onSendOrderFormWhatsApp,
                    isSendingWhatsApp: isSendingOrderFormWhatsApp,
                    whatsAppSent: orderFormWhatsAppSent,
                  ),
                ),
              ],
              if (paid > 0 || ticket.isLoan == true) ...[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress.isNaN ? 0 : progress,
                    minHeight: 6,
                    backgroundColor: PosTokens.line,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      fullyPaid ? _kRegularGreen : _kProgressOrange,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.ticketPaidOfTotal(
                    paid.toCurrencyFormatted(),
                    total.toCurrencyFormatted(),
                  ),
                  style: GoogleFonts.outfit(
                    fontSize: 12,
                    color: PosTokens.ink2,
                  ),
                ),
              ],
              if (primary != null || canManage || onPrint != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (primary != null)
                      Expanded(
                        child: FilledButton(
                          key: ValueKey('ticket_primary_${ticket.id}'),
                          onPressed: primary.onPressed,
                          style: FilledButton.styleFrom(
                            backgroundColor: primary.color,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: primary.color.withValues(
                              alpha: 0.7,
                            ),
                            disabledForegroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(48),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (primary.busy) ...[
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 10),
                              ] else if (primary.icon != null) ...[
                                Icon(primary.icon, size: 20),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: Text(
                                  primary.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.outfit(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (canManage || onPrint != null) ...[
                      const SizedBox(width: 8),
                      IconButton(
                        key: ValueKey('ticket_more_${ticket.id}'),
                        onPressed: () => _showMoreSheet(
                          context,
                          canDelete: canDelete,
                          canSelect: canManage,
                        ),
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).moreButtonTooltip,
                        style: IconButton.styleFrom(
                          backgroundColor: PosTokens.surface2,
                          fixedSize: const Size(48, 48),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: const BorderSide(color: PosTokens.line),
                          ),
                        ),
                        icon: const Icon(
                          Icons.more_horiz_rounded,
                          color: PosTokens.ink2,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  (String, Color, Color) _statusStyle(
    BuildContext context, {
    required double paid,
    required double remaining,
  }) {
    if (paid > 0 && remaining > 0) {
      return (
        context.flipperL10n.ticketStatusPartial,
        const Color(0xFFC62828),
        const Color(0xFFFFEBEE),
      );
    }
    switch (resumedPlace) {
      case ResumedTicketPlace.thisTill:
        return (
          context.flipperL10n.ticketStatusInYourCart,
          _kCollectBlue,
          _kCollectBlue.withValues(alpha: 0.12),
        );
      case ResumedTicketPlace.otherTill:
        return (
          context.flipperL10n.ticketStatusOpenOnAnotherTill,
          const Color(0xFFB45309),
          const Color(0xFFFFF7ED),
        );
      case ResumedTicketPlace.queued:
        break;
    }
    if ((ticket.status ?? '').toLowerCase() == PARKED) {
      return (
        context.flipperL10n.ticketStatusAwaitingPayment,
        _kAwaitingFg,
        _kAwaitingBg,
      );
    }
    final statusExt = TicketStatusExtension.fromString(ticket.status ?? PARKED);
    return (
      statusExt.displayName,
      statusExt.color,
      statusExt.color.withValues(alpha: 0.15),
    );
  }

  Widget _moneyCol(
    String label,
    String value, {
    required Color valueColor,
    bool emphasize = false,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: GoogleFonts.outfit(
            fontSize: 10,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.4,
            color: Colors.grey[600],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: GoogleFonts.outfit(
            fontSize: 13,
            fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  Widget _squareIconBtn({
    required IconData icon,
    required Color color,
    required VoidCallback? onPressed,
    required String tooltip,
    Key? key,
  }) {
    return Tooltip(
      key: key,
      message: tooltip,
      child: Material(
        color: Colors.grey[100],
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey[300]!),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      ),
    );
  }

  String _formatDate(DateTime? date) {
    if (date == null) return '—';
    final local = date.toLocal();
    return '${local.month.toString().padLeft(2, '0')}/${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
}

/// Ticket Review + Handover workflow: replaces the plain "Reviewed" status
/// pill with a 3-step progress indicator — "Reviewed" (done) →
/// "Print Order Form" → "WhatsApp". Printing/sending produces an Order Form
/// (item names + quantities, not a receipt) so stock can be released before
/// the real handover; it does not change ticket status or touch RRA/EBM.
class _ReviewToOrderFormStepper extends StatelessWidget {
  const _ReviewToOrderFormStepper({
    required this.onPrintOrderForm,
    required this.isPrinting,
    required this.onSendWhatsApp,
    required this.isSendingWhatsApp,
    required this.whatsAppSent,
  });

  final VoidCallback? onPrintOrderForm;
  final bool isPrinting;
  final VoidCallback? onSendWhatsApp;
  final bool isSendingWhatsApp;
  final bool whatsAppSent;

  static const Color _accent = Color(0xFF0D9488);
  static const Color _whatsapp = Color(0xFF16A34A);

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _node(
          label: context.flipperL10n.ticketStatusReviewed,
          icon: Icons.check,
          done: true,
        ),
        _connector(),
        _actionNode(
          label: context.flipperL10n.ticketPrint,
          icon: Icons.print_outlined,
          onTap: isPrinting ? null : onPrintOrderForm,
          busy: isPrinting,
        ),
        _connector(),
        _actionNode(
          label: whatsAppSent ? context.flipperL10n.ticketSent : 'WhatsApp',
          icon: whatsAppSent ? Icons.check : Icons.chat_outlined,
          onTap: isSendingWhatsApp ? null : onSendWhatsApp,
          busy: isSendingWhatsApp,
          done: whatsAppSent,
          accent: _whatsapp,
        ),
      ],
    );
  }

  Widget _connector() {
    return Container(
      width: 10,
      height: 2,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      color: _accent.withValues(alpha: 0.5),
    );
  }

  Widget _actionNode({
    required String label,
    required IconData icon,
    required VoidCallback? onTap,
    bool busy = false,
    bool done = false,
    Color accent = _accent,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: _node(
          label: label,
          icon: icon,
          done: done,
          busy: busy,
          accent: accent,
        ),
      ),
    );
  }

  Widget _node({
    required String label,
    required IconData icon,
    required bool done,
    bool busy = false,
    Color accent = _accent,
  }) {
    final fg = done ? Colors.white : accent;
    final bg = done ? accent : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent, width: done ? 0 : 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                valueColor: AlwaysStoppedAnimation<Color>(fg),
              ),
            )
          else
            Icon(icon, size: 11, color: fg),
          const SizedBox(width: 3),
          Text(
            label,
            style: GoogleFonts.outfit(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _TicketPrimaryAction {
  const _TicketPrimaryAction({
    required this.label,
    required this.color,
    required this.onPressed,
    this.busy = false,
    this.icon,
  });

  final String label;
  final Color color;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;
}
