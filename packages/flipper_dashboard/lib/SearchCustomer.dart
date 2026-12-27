// ignore_for_file: unused_result

import 'package:demo_ui_components/demo_ui_components.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/flipper_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_routing/app.dialogs.dart';
import 'package:flipper_dashboard/dialog_status.dart';
import 'package:flipper_dashboard/pos_layout_breakpoints.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_models/providers/transactions_provider.dart';
import 'dart:async';
import 'package:flipper_dashboard/providers/business_agents_provider.dart';
import 'package:flipper_dashboard/providers/customer_provider.dart';
import 'package:flipper_dashboard/providers/customer_phone_provider.dart';
import 'package:flipper_dashboard/features/sale_agent/sale_agent_assignment_sheet.dart';
import 'package:flipper_dashboard/utils/resume_transaction_helper.dart';
import 'package:flipper_dashboard/utils/sale_agent_commission.dart';
import 'package:wolt_modal_sheet/wolt_modal_sheet.dart';

class CustomDropdownButton extends StatefulWidget {
  final List<String> items;
  final String selectedItem;
  final ValueChanged<String> onChanged;
  final String label;
  final IconData? icon;
  final bool compact;

  /// When true, renders a compact [IconButton] that opens the same sheet as
  /// the full chip (used inside the customer search [suffixIcon] row).
  final bool iconOnly;

  /// Icon tint when [iconOnly] is true (e.g. match customer add [Colors.blue]).
  final Color? iconOnlyIconColor;

  /// Display text for an item; the raw item stays the value passed to
  /// [onChanged]. Defaults to the item itself.
  final String Function(String item)? itemLabel;

  const CustomDropdownButton({
    Key? key,
    required this.items,
    required this.selectedItem,
    required this.onChanged,
    required this.label,
    this.icon,
    this.compact = false,
    this.iconOnly = false,
    this.iconOnlyIconColor,
    this.itemLabel,
  }) : super(key: key);

  @override
  _CustomDropdownButtonState createState() => _CustomDropdownButtonState();
}

class _CustomDropdownButtonState extends State<CustomDropdownButton> {
  String _label(String item) => widget.itemLabel?.call(item) ?? item;

  void _showDropdown() {
    WoltModalSheet.show(
      context: context,
      pageListBuilder: (context) => [
        WoltModalSheetPage(
          isTopBarLayerAlwaysVisible: true,
          topBarTitle: ModalSheetTopBarTitle(widget.label),
          pageTitle: ModalSheetTitle(widget.label),
          trailingNavBarWidget: const WoltModalSheetCloseButton(),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: widget.items.map((String value) {
                final isSelected = value == widget.selectedItem;
                return ListTile(
                  title: Text(
                    _label(value),
                    style: TextStyle(
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.normal,
                      color: isSelected ? Colors.blue : Colors.black,
                    ),
                  ),
                  trailing: isSelected
                      ? const Icon(Icons.check, color: Colors.blue)
                      : null,
                  onTap: () {
                    widget.onChanged(value);
                    Navigator.of(context).pop();
                  },
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.iconOnly) {
      return IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
        tooltip: '${widget.label}: ${_label(widget.selectedItem)}',
        icon: Icon(
          widget.icon ?? Icons.arrow_drop_down_circle_outlined,
          size: 20,
          color: widget.iconOnlyIconColor ?? Colors.black54,
        ),
        onPressed: _showDropdown,
      );
    }

    return GestureDetector(
      onTap: _showDropdown,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: widget.compact ? 8 : 12,
          vertical: widget.compact ? 6 : 8,
        ),
        decoration: BoxDecoration(
          color: Colors.grey[200],
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.icon != null)
              Icon(
                widget.icon,
                size: widget.compact ? 14 : 16,
                color: Colors.black54,
              ),
            if (widget.icon != null) SizedBox(width: widget.compact ? 2 : 4),
            Flexible(
              child: Text(
                _label(widget.selectedItem),
                style: TextStyle(
                  color: Colors.black87,
                  fontSize: widget.compact ? 12 : 14,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(width: widget.compact ? 2 : 4),
            Icon(Icons.arrow_drop_down, size: widget.compact ? 16 : 20),
          ],
        ),
      ),
    );
  }
}

class SearchInputWithDropdown extends ConsumerStatefulWidget {
  /// When true, removes outer padding so the parent (e.g. checkout cart pane)
  /// controls horizontal alignment; matches desktop POS mock.
  final bool embeddedInCheckoutPane;

  const SearchInputWithDropdown({Key? key, this.embeddedInCheckoutPane = false})
    : super(key: key);

  @override
  ConsumerState<SearchInputWithDropdown> createState() =>
      _SearchInputWithDropdownState();
}

class _SearchInputWithDropdownState
    extends ConsumerState<SearchInputWithDropdown> {
  final TextEditingController _searchController = TextEditingController();
  final _dialogService = locator<DialogService>();

  // Layer link used to anchor the floating results below the search field
  final LayerLink _layerLink = LayerLink();

  String _selectedCustomerType = 'Walk-in';
  String _selectedSaleType = 'Outgoing- Sale';
  List<Customer> _searchResults = [];
  Timer? _debounceTimer;
  String? _selectedCustomerId;

  OverlayEntry? _overlayEntry;

  @override
  void initState() {
    super.initState();
    _selectedCustomerType = 'Walk-in';
    _selectedSaleType = 'Outgoing- Sale';
    // Riverpod [ref] is not available until after [initState] completes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_initializeSearchBox());
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) {
          unawaited(_saveTransactionMetadata());
        }
      });
    });
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    _removeOverlay();
    super.dispose();
  }

  // ─── Overlay management ────────────────────────────────────────────────────

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _showOverlay(ITransaction? transaction) {
    _removeOverlay();
    if (_searchResults.isEmpty) return;

    final overlay = Overlay.of(context);
    _overlayEntry = OverlayEntry(
      builder: (ctx) => Stack(
        children: [
          // Transparent barrier – tapping outside dismisses the dropdown
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _removeOverlay,
              child: const SizedBox.expand(),
            ),
          ),
          _FloatingResults(
            layerLink: _layerLink,
            results: _searchResults,
            selectedId: _selectedCustomerId,
            onSelect: (customer) {
              if (transaction == null) return;
              setState(() => _selectedCustomerId = customer.id);
              _addCustomerToTransaction(customer, transaction);
              _removeOverlay();
            },
          ),
        ],
      ),
    );
    overlay.insert(_overlayEntry!);
  }

  // ─── Initialisation ────────────────────────────────────────────────────────

  Future<void> _initializeSearchBox() async {
    final transaction = ref.read(
      pendingTransactionStreamProvider(isExpense: false),
    );

    if (transaction.value != null) {
      final customer = await TransactionInitializationHelper.initializeCustomer(
        ref,
        transaction.value!,
      );

      if (!mounted) return;

      if (customer != null) {
        _searchController.text = customer.custNm ?? '';
        return;
      }
    }

    if (!mounted) return;

    final existingCustomerName = ProxyService.box.customerName();
    if (existingCustomerName != null) {
      _searchController.text = existingCustomerName;
    } else {
      _searchController.clear();
      ref.read(customerPhoneNumberProvider.notifier).state = null;
    }
  }

  // ─── Customer actions ──────────────────────────────────────────────────────

  Future<void> _removeCustomer() async {
    final transaction = ref.read(
      pendingTransactionStreamProvider(isExpense: false),
    );
    ProxyService.box.remove(key: 'customerTin');
    if (transaction.value?.id != null) {
      final oldCustomerId = transaction.value!.customerId;
      await ProxyService.getStrategy(
        Strategy.capella,
      ).removeCustomerFromTransaction(transaction: transaction.value!);
      if (oldCustomerId != null) {
        ref.invalidate(attachedCustomerProvider(oldCustomerId));
      }
      ref.invalidate(transactionByIdProvider(transaction.value!.id));
      // Same reasoning as the attach path: don't re-subscribe the live pending
      // observer (it can spawn a new empty pending cart). The by-id invalidate
      // above plus the live observer already reflect the removed customer.
      setState(() => _searchController.clear());
      ref.read(customerPhoneNumberProvider.notifier).state = null;
      await ProxyService.box.remove(key: 'customerName');
      await ProxyService.box.remove(key: 'currentSaleCustomerPhoneNumber');
    }
  }

  void _performSearch(String searchKey) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 400), () async {
      if (searchKey.isEmpty) {
        setState(() => _searchResults = []);
        _removeOverlay();
        return;
      }
      try {
        List<Customer> customers = [];
        String? branchId = ProxyService.box.getBranchId();
        if (branchId != null && branchId.isNotEmpty) {
          customers = await ProxyService.getStrategy(
            Strategy.capella,
          ).customers(key: searchKey, branchId: branchId);
        }
        setState(() => _searchResults = customers);
        final pending = ref.read(
          pendingTransactionStreamProvider(isExpense: false),
        );
        final transaction = pending.hasValue ? pending.requireValue : null;
        _showOverlay(transaction);
      } catch (e) {
        talker.warning('Error searching customers: $e');
        setState(() => _searchResults = []);
        _removeOverlay();
      }
    });
  }

  Future<void> _saveTransactionMetadata() async {
    final transaction = ref.read(
      pendingTransactionStreamProvider(isExpense: false),
    );
    if (transaction.value?.id != null) {
      try {
        await ProxyService.getStrategy(Strategy.capella).updateTransaction(
          transactionId: transaction.value!.id,
          customerType: _selectedCustomerType,
        );
        final stockInOutType = _selectedSaleType == 'Agent Sale' ? '11' : '11';
        await ProxyService.box.writeString(
          key: 'stockInOutType',
          value: stockInOutType,
        );
        talker.info(
          'Transaction metadata updated: customerType=$_selectedCustomerType, saleType=$_selectedSaleType',
        );
      } catch (e) {
        talker.warning('Error saving transaction metadata: $e');
      }
    }
  }

  void _addCustomerToTransaction(
    Customer customer,
    ITransaction transaction,
  ) async {
    final customerNameController = ref.read(customerNameControllerProvider);
    try {
      customerNameController.text = customer.custNm!;
      await ProxyService.getStrategy(
        Strategy.capella,
      ).assignCustomerToTransaction(
        customer: customer,
        transaction: transaction,
      );
      await ProxyService.box.writeString(
        key: 'customerName',
        value: customer.custNm!,
      );
      await ProxyService.box.writeString(
        key: 'currentSaleCustomerPhoneNumber',
        value: customer.telNo ?? '',
      );
      if (customer.custTin != null && customer.custTin!.isNotEmpty) {
        unawaited(
          ProxyService.box.writeString(
            key: 'customerTin',
            value: customer.custTin!,
          ),
        );
      }
      ref.read(customerPhoneNumberProvider.notifier).state = customer.telNo;
      ref.invalidate(attachedCustomerProvider(customer.id));
      // Do NOT invalidate pendingTransactionStreamProvider here. That tears down
      // the live Ditto pending-cart observer and re-subscribes; the fresh
      // subscription can momentarily read an empty result and spawn a brand-new
      // pending cart via _ensureNextPendingCartIfNeeded — clearing the current
      // cart and losing the sale (the "customer attach completes/regenerates the
      // transaction" bug). The live observer already re-emits the same row with
      // the customer attached; just refresh the by-id view, which observes the
      // same transaction id and can never create a new transaction.
      ref.invalidate(transactionByIdProvider(transaction.id));
      setState(() {
        _searchResults = [];
        _searchController.clear();
        _selectedCustomerId = null;
      });
    } catch (e, s) {
      talker.warning('Error adding customer to transaction: $s');
      showToast(context, '$e', tone: FlipperMessageTone.error);
    }
  }

  // ─── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final customerId = ref.watch(
      pendingTransactionStreamProvider(
        isExpense: false,
      ).select((a) => a.asData?.value.customerId),
    );
    final attachedCustomerAsync = ref.watch(
      attachedCustomerProvider(customerId),
    );
    final attachedCustomer = attachedCustomerAsync.maybeWhen(
      data: (customer) => customer,
      orElse: () => null,
    );

    return Padding(
      padding: widget.embeddedInCheckoutPane
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: _buildSearchField(attachedCustomer),
    );
  }

  /// The search text field wrapped in a [CompositedTransformTarget] so the
  /// floating results overlay can be anchored directly below it at any
  /// screen resolution.
  Widget _buildSearchField(Customer? attachedCustomer) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: TextFormField(
        readOnly: attachedCustomer != null,
        controller: _searchController,
        style: widget.embeddedInCheckoutPane ? PosTokens.body : null,
        onChanged: _performSearch,
        onTap: () {
          if (_searchResults.isNotEmpty) {
            final pending = ref.read(
              pendingTransactionStreamProvider(isExpense: false),
            );
            final transaction = pending.hasValue ? pending.requireValue : null;
            _showOverlay(transaction);
          }
        },
        decoration: InputDecoration(
          hintText: context.flipperL10n.searchCustomer,
          hintStyle: widget.embeddedInCheckoutPane
              ? const TextStyle(fontSize: 13, color: PosTokens.ink4)
              : null,
          prefixIcon: Icon(
            widget.embeddedInCheckoutPane
                ? FluentIcons.search_20_regular
                : Icons.search,
            size: widget.embeddedInCheckoutPane ? 18 : null,
            color: widget.embeddedInCheckoutPane
                ? PosTokens.ink3
                : PosLayoutBreakpoints.posAccentBlue,
          ),
          prefixIconConstraints: widget.embeddedInCheckoutPane
              ? const BoxConstraints(minWidth: 38, minHeight: 38)
              : null,
          suffixIcon: Padding(
            padding: const EdgeInsetsDirectional.only(end: 4.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomDropdownButton(
                  iconOnly: true,
                  iconOnlyIconColor: PosLayoutBreakpoints.posAccentBlue,
                  items: const ['Walk-in', 'Shop'],
                  itemLabel: (item) => _customerTypeLabel(context, item),
                  selectedItem: _selectedCustomerType,
                  onChanged: (value) {
                    setState(() => _selectedCustomerType = value);
                    _saveTransactionMetadata();
                  },
                  label: context.flipperL10n.searchCustomerType,
                  icon: Icons.directions_walk,
                ),
                CustomDropdownButton(
                  iconOnly: true,
                  iconOnlyIconColor: PosLayoutBreakpoints.posAccentBlue,
                  items: const ['Outgoing- Sale', 'Agent Sale'],
                  itemLabel: (item) => _saleTypeLabel(context, item),
                  selectedItem: _selectedSaleType,
                  onChanged: (value) {
                    setState(() => _selectedSaleType = value);
                    _saveTransactionMetadata();
                  },
                  label: context.flipperL10n.searchSaleType,
                  icon: FluentIcons.call_outbound_20_regular,
                ),
                const _SearchCustomerAgentSuffix(),
                if (attachedCustomer != null)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 40,
                    ),
                    icon: const Icon(
                      FluentIcons.person_delete_20_regular,
                      color: Colors.red,
                    ),
                    onPressed: _removeCustomer,
                  )
                else
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 40,
                    ),
                    onPressed: () {
                      locator<RouterService>().navigateTo(CustomersRoute());
                    },
                    icon: Icon(
                      FluentIcons.person_add_16_regular,
                      color: PosLayoutBreakpoints.posAccentBlue,
                    ),
                  ),
              ],
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(
              widget.embeddedInCheckoutPane ? PosTokens.radiusMd : 12.0,
            ),
            borderSide: BorderSide(
              color: PosTokens.line,
              width: widget.embeddedInCheckoutPane ? 1 : 1.5,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(
              widget.embeddedInCheckoutPane ? PosTokens.radiusMd : 12.0,
            ),
            borderSide: const BorderSide(color: PosTokens.blue, width: 1.5),
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(
              widget.embeddedInCheckoutPane ? PosTokens.radiusMd : 12.0,
            ),
            borderSide: BorderSide(
              color: PosTokens.line,
              width: widget.embeddedInCheckoutPane ? 1 : 1.5,
            ),
          ),
          filled: true,
          fillColor: PosTokens.surface,
          isDense: widget.embeddedInCheckoutPane ? true : null,
          contentPadding: widget.embeddedInCheckoutPane
              ? const EdgeInsets.symmetric(vertical: 10)
              : null,
        ),
      ),
    );
  }
}

class _SearchCustomerAgentSuffix extends ConsumerWidget {
  const _SearchCustomerAgentSuffix();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final agentFields = ref.watch(
      pendingTransactionStreamProvider(isExpense: false).select((a) {
        final t = a.asData?.value;
        if (t == null) return null;
        return (
          transaction: t,
          uid: t.attributedAgentUserId,
          commissionType: t.agentCommissionType,
          commissionValue: t.agentCommissionValue,
          commissionAmount: t.agentCommissionAmount,
        );
      }),
    );

    if (agentFields == null) {
      return IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
        tooltip: context.flipperL10n.searchAssignAgent,
        onPressed: null,
        icon: Icon(
          Icons.support_agent,
          color: PosLayoutBreakpoints.posAccentBlue,
        ),
      );
    }

    final uid = agentFields.uid;
    final hasAgent = uid != null && uid.isNotEmpty;
    final transaction = agentFields.transaction;

    if (!hasAgent) {
      return IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
        tooltip: context.flipperL10n.searchAssignAgent,
        onPressed: () => showSaleAgentAssignmentSheet(
          context: context,
          ref: ref,
          transaction: transaction,
        ),
        icon: Icon(
          Icons.support_agent,
          color: PosLayoutBreakpoints.posAccentBlue,
        ),
      );
    }

    final nameAsync = ref.watch(attributedAgentNameProvider(uid));
    final label = nameAsync.maybeWhen(
      data: (n) => n ?? context.flipperL10n.searchAgent,
      orElse: () => context.flipperL10n.searchAgent,
    );
    final commissionLabel = formatSaleAgentCommissionLabel(
      commissionType: agentFields.commissionType,
      commissionValue: agentFields.commissionValue,
      resolvedAmount: agentFields.commissionAmount,
    );

    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: Material(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => showSaleAgentAssignmentSheet(
            context: context,
            ref: ref,
            transaction: transaction,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.support_agent,
                  size: 18,
                  color: PosLayoutBreakpoints.posAccentBlue,
                ),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 100),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: GoogleFonts.outfit(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF1E40AF),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (commissionLabel.isNotEmpty)
                        Text(
                          commissionLabel,
                          style: GoogleFonts.outfit(
                            fontSize: 10,
                            color: const Color(0xFF3B82F6),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 2),
                GestureDetector(
                  onTap: () async {
                    await persistSaleAgentAttribution(
                      ref,
                      transaction,
                      clear: true,
                    );
                  },
                  child: const Icon(
                    Icons.close,
                    size: 16,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Floating results overlay ──────────────────────────────────────────────

/// Renders a floating card directly below the search field using
/// [CompositedTransformFollower], regardless of where the widget sits
/// inside the widget tree or what screen size/resolution is in use.
class _FloatingResults extends StatelessWidget {
  final LayerLink layerLink;
  final List<Customer> results;
  final String? selectedId;
  final ValueChanged<Customer> onSelect;

  const _FloatingResults({
    required this.layerLink,
    required this.results,
    required this.selectedId,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    // Measure available height so the list never overflows the screen.
    final screenHeight = MediaQuery.of(context).size.height;
    final maxListHeight = screenHeight * 0.4;

    return Positioned(
      // Required for OverlayEntry – actual position is driven by the follower.
      top: 0,
      left: 0,
      child: CompositedTransformFollower(
        link: layerLink,
        showWhenUnlinked: false,
        // Place the top-left of the follower at the bottom-left of the target.
        targetAnchor: Alignment.bottomLeft,
        followerAnchor: Alignment.topLeft,
        offset: const Offset(0, 4),
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          color: Colors.white,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: 280,
              maxWidth: 480,
              maxHeight: maxListHeight,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 8),
                shrinkWrap: true,
                itemCount: results.length,
                separatorBuilder: (_, __) =>
                    Divider(height: 1, color: Colors.grey.shade100),
                itemBuilder: (context, index) {
                  final customer = results[index];
                  final isSelected = selectedId == customer.id;
                  return InkWell(
                    onTap: () => onSelect(customer),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          // Avatar circle
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: kcPrimaryColor.withAlpha(20),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Center(
                              child: Text(
                                customer.custNm?.isNotEmpty == true
                                    ? customer.custNm![0].toUpperCase()
                                    : '?',
                                style: const TextStyle(
                                  color: kcPrimaryColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  customer.custNm ??
                                      context.flipperL10n.dashUnknown,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                    color: Colors.black87,
                                  ),
                                ),
                                if ((customer.custTin?.isNotEmpty ?? false) ||
                                    (customer.telNo?.isNotEmpty ?? false)) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      if (customer.custTin?.isNotEmpty ??
                                          false) ...[
                                        Icon(
                                          FluentIcons.document_text_16_regular,
                                          size: 12,
                                          color: Colors.grey.shade500,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          customer.custTin!,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                      if (customer.telNo?.isNotEmpty ??
                                          false) ...[
                                        Icon(
                                          FluentIcons.phone_16_regular,
                                          size: 12,
                                          color: Colors.grey.shade500,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          customer.telNo!,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            child: isSelected
                                ? const Icon(
                                    FluentIcons.checkmark_circle_24_filled,
                                    key: ValueKey('checked'),
                                    color: kcPrimaryColor,
                                  )
                                : Icon(
                                    FluentIcons.add_circle_24_regular,
                                    key: const ValueKey('add'),
                                    color: kcPrimaryColor.withAlpha(80),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Display text for a stored customer-type value ('Walk-in' / 'Shop').
String _customerTypeLabel(BuildContext context, String value) {
  switch (value) {
    case 'Walk-in':
      return context.flipperL10n.checkoutWalkIn;
    case 'Shop':
      return context.flipperL10n.searchCustomerTypeShop;
    default:
      return value;
  }
}

/// Display text for a stored sale-type value ('Outgoing- Sale' / 'Agent Sale').
String _saleTypeLabel(BuildContext context, String value) {
  switch (value) {
    case 'Outgoing- Sale':
      return context.flipperL10n.searchSaleTypeOutgoing;
    case 'Agent Sale':
      return context.flipperL10n.searchSaleTypeAgent;
    default:
      return value;
  }
}
