import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, FlipperMessenger;
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_models/providers/transaction_items_provider.dart';
import 'package:flipper_dashboard/new_ticket.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/providers/pos_payment_role_provider.dart';
import 'package:flipper_models/providers/tickets_provider.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'package:flipper_models/providers/ticket_selection_provider.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:stacked_services/stacked_services.dart';

import 'package:flipper_models/helpers/ticket_review_actions.dart';

import '../widgets/tickets_list.dart';
import 'review_queue_screen.dart';

const Color _ticketFilterBlue = Color(0xff006AFE);
const Color _ticketFilterLoanPurple = Color(0xFF6B4EA2);
const Color _ticketFilterLayawayTeal = Color(0xFF0D9488);
const Color _ticketFilterRegularGreen = Color(0xFF2E7D32);
const Color _ticketHeaderStripBg = Color(0xFFF2F4F7);
const Color _ticketIconCircleBorder = Color(0xFFE0E4EB);
const Color _kReviewQueueBadge = Color(0xFF7C3AED);

class TicketsScreen extends StatefulHookConsumerWidget {
  const TicketsScreen({
    Key? key,
    required this.transaction,
    this.showAppBar = true,
  }) : super(key: key);

  final ITransaction? transaction;
  final bool showAppBar;

  @override
  _TicketsScreenState createState() => _TicketsScreenState();
}

class _TicketsScreenState extends ConsumerState<TicketsScreen>
    with TicketsListMixin {
  final _routerService = locator<RouterService>();

  void _selectAllTickets(WidgetRef ref) {
    final visibleTickets = getCurrentTickets();
    if (visibleTickets.isNotEmpty) {
      ref.read(ticketSelectionProvider.notifier).selectAll(visibleTickets);
    }
  }

  Future<void> _deleteSelectedTickets(WidgetRef ref) async {
    final selectedIds = ref.read(ticketSelectionProvider);
    final visibleTickets = getCurrentTickets();
    final visibleTicketIds = visibleTickets.map((t) => t.id).toSet();

    // Filter to only include visible tickets
    final validSelectedIds = selectedIds
        .where((id) => visibleTicketIds.contains(id))
        .toSet();

    // Clear invalid selections
    if (validSelectedIds.length != selectedIds.length) {
      ref.read(ticketSelectionProvider.notifier).clearSelection();
      // Re-select only valid tickets
      final validTickets = visibleTickets
          .where((t) => validSelectedIds.contains(t.id))
          .toList();
      if (validTickets.isNotEmpty) {
        ref.read(ticketSelectionProvider.notifier).selectAll(validTickets);
      }
    }

    if (validSelectedIds.isEmpty) return;

    final selectedTickets = visibleTickets
        .where((t) => validSelectedIds.contains(t.id))
        .toList();

    // Filter decomposable/deletable tickets
    final List<ITransaction> deletableTickets = [];
    final List<ITransaction> nonDeletableTickets = [];

    for (final ticket in selectedTickets) {
      if (await canDeleteTicket(ticket)) {
        deletableTickets.add(ticket);
      } else {
        nonDeletableTickets.add(ticket);
      }
    }

    if (deletableTickets.isEmpty &&
        nonDeletableTickets.isNotEmpty &&
        !kDebugMode &&
        ProxyService.box.enableDebug() != true) {
      if (mounted) {
        final allReviewBlocked = nonDeletableTickets.every(
          (t) => isTicketDeleteBlockedByReviewWorkflow(t.status),
        );
        showCustomSnackBarUtil(
          context,
          allReviewBlocked
              ? context.flipperL10n.ticketsCannotDeleteReviewed
              : context.flipperL10n.ticketsCannotDeleteSelected,
          type: NotificationType.warning,
        );
      }
      return;
    }

    showDeletionConfirmationSnackBar(
      context,
      deletableTickets,
      (ticket) => context.flipperL10n.ticketNumberRef(
        ticket.reference ?? ticket.id.substring(0, 8),
      ),
      () async {
        try {
          final deletableIds = deletableTickets.map((t) => t.id).toSet();
          await deleteSelectedTickets(deletableIds);
          ref.read(ticketSelectionProvider.notifier).clearSelection();
          // Force refresh the transaction provider to update the stream
          ref.invalidate(pendingTransactionStreamProvider(isExpense: false));
          if (mounted) {
            setState(() {});
            showCustomSnackBarUtil(
              context,
              context.flipperL10n.ticketsDeletedSuccess(deletableIds.length),
              type: NotificationType.success,
            );
          }
        } catch (e) {
          if (mounted) {
            setState(() {});
            showCustomSnackBarUtil(
              context,
              context.flipperL10n.ticketsDeleteSelectedFailed,
              type: NotificationType.error,
            );
          }
        }
      },
    );
  }

  void _onCreateTicket(BuildContext context, int itemCount) {
    if (itemCount > 0) {
      showDialog(
        context: context,
        builder: (context) {
          return NewTicket(transaction: widget.transaction!, onClose: () {});
        },
      );
    } else {
      ScaffoldMessenger.of(context).showFlipperMessage(
        context.flipperL10n.ticketAddItemsFirst,
        duration: const Duration(seconds: 2),
        tone: FlipperMessageTone.warning,
      );
    }
  }

  /// Items on the cart a new ticket would park, or null when the screen was
  /// opened for an already-named (resumed) ticket and Create doesn't apply.
  int? _createTicketItemCount(WidgetRef ref) {
    final transaction = widget.transaction;
    final isResumedTicket =
        transaction?.ticketName != null && transaction!.ticketName!.isNotEmpty;
    if (isResumedTicket) return null;
    return transaction != null
        ? ref
              .watch(transactionItemsProvider(transactionId: transaction.id))
              .maybeWhen(data: (items) => items.length, orElse: () => 0)
        : 0;
  }

  Widget _buildTicketFilterChips({bool compact = false}) {
    final l10n = context.flipperL10n;
    Widget dot(Color c) => Container(
      margin: const EdgeInsets.only(right: 6),
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: c, shape: BoxShape.circle),
    );

    Widget chip(String id, String label, {Color? dotColor}) {
      final selected = ticketKindFilter == id;
      final Color selectedAccent = switch (id) {
        'loan' => _ticketFilterLoanPurple,
        'layaway' => _ticketFilterLayawayTeal,
        'regular' => _ticketFilterRegularGreen,
        _ => _ticketFilterBlue,
      };
      final Color selectedBg = switch (id) {
        'loan' => const Color(0xFFF3E5F5),
        'layaway' => const Color(0xFFE0F2F1),
        'regular' => const Color(0xFFE8F5E9),
        _ => const Color(0xFFE8F1FF),
      };
      return Padding(
        padding: EdgeInsets.only(right: compact ? 6 : 8),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('ticket_filter_$id'),
            onTap: () => updateTicketKindFilter(id),
            borderRadius: BorderRadius.circular(24),
            child: Container(
              // Phones: 40dp tall, no radio circle, so all four fit at 360dp.
              padding: compact
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
                  : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: selected ? selectedBg : Colors.white,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: selected ? selectedAccent : Colors.grey[300]!,
                  width: selected ? 1.5 : 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (dotColor != null) dot(dotColor),
                  Text(
                    label,
                    style: GoogleFonts.outfit(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: selected ? selectedAccent : Colors.black87,
                    ),
                  ),
                  if (!compact) const SizedBox(width: 8),
                  if (!compact)
                    Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected ? selectedAccent : Colors.grey[400]!,
                          width: 1.5,
                        ),
                        color: selected ? selectedAccent : Colors.transparent,
                      ),
                      alignment: Alignment.center,
                      child: selected
                          ? Container(
                              width: 6,
                              height: 6,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white,
                              ),
                            )
                          : null,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('all', l10n.ticketFilterAll),
          chip('loan', l10n.ticketLoan, dotColor: _ticketFilterLoanPurple),
          chip(
            'layaway',
            l10n.ticketLayaway,
            dotColor: _ticketFilterLayawayTeal,
          ),
          chip(
            'regular',
            l10n.ticketRegular,
            dotColor: _ticketFilterRegularGreen,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 600;
        final horizontalPadding = isMobile ? 8.0 : 16.0;
        final buttonFontSize = isMobile ? 14.0 : 16.0;
        final titleFontSize = isMobile ? 16.0 : 20.0;

        ButtonStyle _headerCircleIconStyle() {
          return IconButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: Colors.black87,
            shape: const CircleBorder(),
            side: const BorderSide(color: _ticketIconCircleBorder, width: 1),
            padding: const EdgeInsets.all(10),
            minimumSize: const Size(40, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          );
        }

        Widget content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Phones get the Create ticket FAB instead of this strip.
            if (!isMobile)
              Consumer(
                builder: (context, ref, _) {
                  final itemCount = _createTicketItemCount(ref);
                  if (itemCount == null) {
                    return const SizedBox.shrink();
                  }

                  return ColoredBox(
                    color: _ticketHeaderStripBg,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding,
                        12,
                        horizontalPadding,
                        12,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            elevation: 0,
                            shadowColor: Colors.transparent,
                            backgroundColor: _ticketFilterBlue,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _onCreateTicket(context, itemCount),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.start,
                            children: [
                              const Icon(
                                Icons.add,
                                size: 20,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                context.flipperL10n.ticketCreate,
                                style: GoogleFonts.outfit(
                                  fontWeight: FontWeight.w600,
                                  fontSize: buttonFontSize,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ).eligibleToSeeIfYouAre(ref, [AccessLevel.ADMIN]),
                      ),
                    ),
                  );
                },
              ),
            if (isMobile)
              const SizedBox(height: 4)
            else
              const SizedBox(
                height: 16,
              ).eligibleToSeeIfYouAre(ref, [UserType.ADMIN]),
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: buildTicketSection(
                  context,
                  filterChips: _buildTicketFilterChips(compact: isMobile),
                ),
              ),
            ),
          ],
        );
        return Scaffold(
          backgroundColor: _ticketHeaderStripBg,
          appBar: widget.showAppBar
              ? AppBar(
                  backgroundColor: Colors.white,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  centerTitle: false,
                  titleSpacing: 12,
                  leadingWidth: 56,
                  bottom: PreferredSize(
                    preferredSize: const Size.fromHeight(1),
                    child: Divider(
                      height: 1,
                      thickness: 1,
                      color: Colors.grey.shade200,
                    ),
                  ),
                  leading: IconButton(
                    style: _headerCircleIconStyle(),
                    onPressed: () {
                      ref
                          .read(ticketSelectionProvider.notifier)
                          .clearSelection();
                      // ignore: unused_result
                      ref.refresh(
                        pendingTransactionStreamProvider(isExpense: false),
                      );
                      _routerService.back();
                    },
                    icon: const Icon(Icons.close, size: 22),
                  ),
                  title: Consumer(
                    builder: (context, ref, _) {
                      final canCollect = ref.watch(
                        canCollectPosPaymentProvider,
                      );
                      final selectedCount = isMobile
                          ? ref.watch(
                              ticketSelectionProvider.select((s) => s.length),
                            )
                          : 0;
                      if (selectedCount > 0) {
                        return Text(
                          context.flipperL10n.ticketsSelectedCount(
                            '$selectedCount',
                          ),
                          style: GoogleFonts.outfit(
                            fontWeight: FontWeight.w700,
                            fontSize: titleFontSize,
                            color: Colors.black,
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            canCollect
                                ? context.flipperL10n.ticketsPendingTitle
                                : context.flipperL10n.ticketsMyTitle,
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.w700,
                              fontSize: titleFontSize,
                              color: Colors.black,
                            ),
                          ),
                          Text(
                            canCollect
                                ? context.flipperL10n.ticketsPendingSubtitle
                                : context.flipperL10n.ticketsMySubtitle,
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.w400,
                              fontSize: isMobile ? 11 : 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  actions: [
                    Consumer(
                      builder: (context, ref, _) {
                        final selection = ref.watch(ticketSelectionProvider);
                        final hasSelection = selection.isNotEmpty;

                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasSelection) ...[
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: IconButton(
                                  style: _headerCircleIconStyle(),
                                  onPressed: () => _deleteSelectedTickets(ref),
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Colors.red,
                                    size: 20,
                                  ),
                                  tooltip: context.flipperL10n
                                      .ticketsDeleteSelectedCount(
                                        '${selection.length}',
                                      ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: IconButton(
                                  style: _headerCircleIconStyle(),
                                  onPressed: () => ref
                                      .read(ticketSelectionProvider.notifier)
                                      .clearSelection(),
                                  icon: Icon(
                                    Icons.clear,
                                    color: Colors.grey.shade700,
                                    size: 20,
                                  ),
                                  tooltip: context.flipperL10n.clearSelection,
                                ),
                              ),
                            ],
                            if (locator<SettingsService>()
                                    .enableTicketReviewWorkflow &&
                                ref.watch(
                                  featureAccessProvider(
                                    userId: ProxyService.box.getUserId() ?? '',
                                    featureName: AppFeature.TicketReview,
                                  ),
                                ))
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    IconButton(
                                      style: _headerCircleIconStyle(),
                                      tooltip:
                                          context.flipperL10n.ticketReviewQueue,
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                const ReviewQueueScreen(),
                                          ),
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.fact_check_outlined,
                                        size: 20,
                                      ),
                                    ),
                                    if (ref.watch(reviewQueueCountProvider) > 0)
                                      Positioned(
                                        right: 2,
                                        top: 2,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: _kReviewQueueBadge,
                                            borderRadius: BorderRadius.circular(
                                              20,
                                            ),
                                          ),
                                          child: Text(
                                            '${ref.watch(reviewQueueCountProvider)}',
                                            style: GoogleFonts.outfit(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: PopupMenuButton<String>(
                                padding: EdgeInsets.zero,
                                splashRadius: 22,
                                onSelected: (value) {
                                  if (value == 'select_all') {
                                    _selectAllTickets(ref);
                                  }
                                },
                                itemBuilder: (context) => [
                                  PopupMenuItem(
                                    value: 'select_all',
                                    child: Row(
                                      children: [
                                        const Icon(Icons.select_all),
                                        const SizedBox(width: 8),
                                        Text(
                                          context.flipperL10n.ticketsSelectAll,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                child: Container(
                                  width: 40,
                                  height: 40,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: _ticketIconCircleBorder,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.more_vert,
                                    size: 22,
                                    color: Colors.grey.shade800,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                )
              : null,
          floatingActionButton: isMobile
              ? Consumer(
                  builder: (context, ref, _) {
                    final itemCount = _createTicketItemCount(ref);
                    if (itemCount == null) return const SizedBox.shrink();
                    return FloatingActionButton.extended(
                      key: const ValueKey('tickets_create_fab'),
                      heroTag: null,
                      backgroundColor: _ticketFilterBlue,
                      foregroundColor: Colors.white,
                      onPressed: () => _onCreateTicket(context, itemCount),
                      icon: const Icon(Icons.add),
                      label: Text(
                        context.flipperL10n.ticketCreate,
                        style: GoogleFonts.outfit(fontWeight: FontWeight.w600),
                      ),
                    ).eligibleToSeeIfYouAre(ref, [AccessLevel.ADMIN]);
                  },
                )
              : null,
          body: content,
        );
      },
    );
  }
}
