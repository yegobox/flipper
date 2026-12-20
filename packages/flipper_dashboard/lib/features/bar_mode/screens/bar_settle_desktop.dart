import 'dart:async';
import 'dart:math' as math;

import 'package:flipper_design_system/flipper_design_system.dart'
    show CLOSEBUTTON, CustomAppBar;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_dashboard/features/bar_mode/bar_credit.dart';
import 'package:flipper_dashboard/features/bar_mode/bar_room_charge.dart';
import 'package:flipper_dashboard/features/bar_mode/bar_split_tender.dart';
import 'package:flipper_dashboard/features/bar_mode/providers/bar_mode_providers.dart';
import 'package:flipper_dashboard/features/bar_mode/theme/bar_tokens.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_credit_tile.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_room_charge_tile.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_split_tender_rows.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_shared_widgets.dart';
import 'package:flipper_dashboard/utils/sale_receipt_settlement.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/sale_completion_helpers.dart';
import 'package:flipper_models/models/hotel_stay.dart';
import 'package:flipper_models/sync/utils/bar_mode_utils.dart';
import 'package:flipper_models/sync/utils/hotel_mode_utils.dart';
import 'package:flipper_services/payment_methods.dart';
import 'package:flipper_services/proxy.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

class BarSettleDesktopScreen extends ConsumerStatefulWidget {
  const BarSettleDesktopScreen({super.key});

  @override
  ConsumerState<BarSettleDesktopScreen> createState() =>
      _BarSettleDesktopScreenState();
}

class _BarSettleDesktopScreenState
    extends ConsumerState<BarSettleDesktopScreen> {
  String _method = 'Cash';
  double _tender = 0;

  /// Set while the table is paid several ways; null for a single method.
  List<SplitTender>? _split;
  bool _settling = false;
  HotelStay? _roomStay;
  BarCreditTerms? _credit;
  final _tenderFocus = FocusNode();
  final _tenderController = TextEditingController(text: '0');
  final _receiptPhoneFocus = FocusNode();
  final _receiptPhoneController = TextEditingController();
  Timer? _phonePersistTimer;
  String? _phoneInitTabId;
  bool _phoneShowError = false;

  static final _rwMobilePhone = RegExp(r'^[1-9]\d{8}$');

  @override
  void dispose() {
    _phonePersistTimer?.cancel();
    _tenderFocus.dispose();
    _tenderController.dispose();
    _receiptPhoneFocus.dispose();
    _receiptPhoneController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tab = ref.read(barModeProvider).activeTab;
    if (tab == null || tab.id == _phoneInitTabId) return;
    _phoneInitTabId = tab.id;
    final fromTab = tab.customerPhone;
    final fromBox = ProxyService.box.currentSaleCustomerPhoneNumber();
    final raw = (fromTab != null && fromTab.isNotEmpty) ? fromTab : fromBox;
    if (raw != null && raw.isNotEmpty) {
      _receiptPhoneController.text = _localPhoneFromStored(raw);
    } else {
      _receiptPhoneController.clear();
    }
  }

  String _localPhoneFromStored(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 12 && digits.startsWith('250')) {
      return digits.substring(3);
    }
    return digits;
  }

  String _receiptPhoneDigits() =>
      _receiptPhoneController.text.replaceAll(RegExp(r'\D'), '');

  bool _receiptPhoneIsValid() => _rwMobilePhone.hasMatch(_receiptPhoneDigits());

  void _onReceiptPhoneChanged(String value, ITransaction tab) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    ProxyService.box.writeString(
      key: 'currentSaleCustomerPhoneNumber',
      value: digits,
    );
    setState(() {
      if (_receiptPhoneIsValid()) _phoneShowError = false;
    });
    _phonePersistTimer?.cancel();
    _phonePersistTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      unawaited(
        ProxyService.getStrategy(Strategy.capella).updateTransaction(
          transaction: tab,
          customerPhone: digits.isEmpty ? '' : digits,
        ),
      );
    });
  }

  /// The bill as tenders: the split rows, or the one method picked.
  List<SplitTender> get _tenders =>
      _split ??
      [
        SplitTender(
          method: _method == BarCredit.method ? kBarCredit : _method,
          amount: _tender,
        ),
      ];

  void _startSplit(double total) {
    final next = addSplitTender(_tenders, total, methods: barSplitMethods);
    if (next != null) setState(() => _split = next);
  }

  /// Removing down to one tender drops back to the single-method view.
  void _onSplitChanged(List<SplitTender> tenders) {
    if (tenders.length > 1) {
      setState(() => _split = tenders);
      return;
    }
    final only = tenders.isEmpty
        ? const SplitTender(method: kBarCash)
        : tenders.first;
    setState(() {
      _split = null;
      _method = only.method == kBarCredit ? BarCredit.method : only.method;
    });
    _setTender(splitTenderIsCash(only.method) ? only.amount : 0);
  }

  void _setTender(double value) {
    final v = value < 0 ? 0.0 : value;
    setState(() => _tender = v);
    _tenderController.text = NumberFormat('#,###').format(v.round());
    _tenderController.selection = TextSelection.collapsed(
      offset: _tenderController.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bar = ref.watch(barModeProvider);
    final table = bar.activeTable;
    final tab = bar.activeTab;
    final cashier = bar.activeCashier;
    if (table == null || tab == null || cashier == null) {
      return const SizedBox.shrink();
    }

    final linesAsync = ref.watch(barTabLinesProvider(tab.id));
    final lines = linesAsync.value ?? [];
    final total = barTabTotal(lines);
    final vat = barVatBreakdown(total);
    final staff = ref.watch(barStaffProvider).value ?? [];

    final grouped = <String, List<TransactionItem>>{};
    for (final line in lines) {
      final key = line.loggedByTenantId ?? 'unknown';
      grouped.putIfAbsent(key, () => []).add(line);
    }

    final isRoomCharge = _split == null && _method == BarRoomCharge.method;
    final isCredit = _split == null && _method == BarCredit.method;
    final canChargeRoom = BarRoomCharge.isAvailable(ref);
    final summary = splitSummary(_tenders, total);
    // Part paid now, the rest owed: a split with a credit row.
    final splitOwed = _split == null ? 0.0 : barSplitCreditPart(summary);
    final onCredit = isCredit || splitOwed > 0;
    final canConfirm =
        !_settling &&
        (isRoomCharge
            ? _roomStay != null
            : isCredit
            ? _credit != null
            : splitOwed > 0
            ? _credit != null && barSplitCreditCanConfirm(summary)
            : _receiptPhoneIsValid() && summary.canConfirm);
    final buttonLooksEnabled = canConfirm || _settling;
    final openedAt = tab.createdAt ?? DateTime.now();
    final openedTime = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(openedAt));
    final elapsed = barFormatDuration(DateTime.now().difference(openedAt));
    final l10n = context.flipperL10n;
    final totalLabel = 'RWF ${NumberFormat('#,###').format(total)}';
    final owedLabel = splitOwed > 0 ? barCreditMoney(splitOwed) : totalLabel;

    return Container(
      color: BarTokens.posBg,
      child: Column(
        children: [
          CustomAppBar(
            key: const ValueKey('bar-settle-app-bar'),
            title: l10n.barSettleBillZone(table.zoneName),
            subtitle: table.name,
            closeButton: CLOSEBUTTON.ICON,
            icon: Icons.arrow_back,
            onPop: () =>
                ref.read(barModeProvider.notifier).setScreen(BarScreen.pos),
            barBackgroundColor: BarTokens.surface,
            bottomSpacer: 64,
            customTrailingWidget: BarAppBarTrailing(
              child: BarCashierChip(
                name: _settleCashierShortName(cashier.name, l10n),
                role: l10n.barSettlingAsManager,
                initials: barTenantInitials(cashier.name),
                color: barColorForName(cashier.name ?? '?'),
              ),
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(28, 28, 20, 28),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: _BillSummaryCard(
                          tableName: table.name,
                          openedLabel: l10n.barOpenedAtElapsed(
                            openedTime,
                            elapsed,
                          ),
                          grouped: grouped,
                          staff: staff,
                          vat: vat,
                        ),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 400,
                  decoration: const BoxDecoration(
                    color: BarTokens.surface,
                    border: Border(left: BorderSide(color: BarTokens.line)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(28, 28, 28, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.payment,
                                style: GoogleFonts.outfit(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                  color: BarTokens.ink1,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                isRoomCharge
                                    ? l10n.barSettleRoomChargeSubtitle
                                    : isCredit
                                    ? l10n.barCreditTileSubtitle
                                    : l10n.barSettleChooseMethod,
                                style: GoogleFonts.outfit(
                                  fontSize: 13.5,
                                  height: 1.35,
                                  color: BarTokens.ink3,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 20),
                              if (_split == null) ...[
                                Row(
                                  children: [
                                    _PaymentMethodCard(
                                      label: l10n.cash,
                                      icon:
                                          Icons.account_balance_wallet_outlined,
                                      selected: _method == 'Cash',
                                      onTap: () =>
                                          setState(() => _method = 'Cash'),
                                    ),
                                    const SizedBox(width: 12),
                                    _PaymentMethodCard(
                                      label: l10n.barMobileMoney,
                                      icon: Icons.smartphone_outlined,
                                      selected: _method == kMobileMoney,
                                      onTap: () => setState(
                                        () => _method = kMobileMoney,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    _PaymentMethodCard(
                                      label: l10n.barCard,
                                      icon: Icons.credit_card_outlined,
                                      selected: _method == kBarCard,
                                      onTap: () =>
                                          setState(() => _method = kBarCard),
                                    ),
                                  ],
                                ),
                                if (canChargeRoom) ...[
                                  const SizedBox(height: 12),
                                  BarRoomChargeTile(
                                    selected: isRoomCharge,
                                    stay: _roomStay,
                                    onTap: () => _pickRoom(mobile: false),
                                  ),
                                ],
                                const SizedBox(height: 12),
                                BarCreditTile(
                                  selected: isCredit,
                                  terms: _credit,
                                  onTap: () => _pickCredit(mobile: false),
                                ),
                                if (!isRoomCharge) ...[
                                  const SizedBox(height: 6),
                                  BarSplitPaymentLink(
                                    onTap: () => _startSplit(total),
                                  ),
                                ],
                              ] else ...[
                                BarSplitTenderRows(
                                  tenders: _split!,
                                  total: total,
                                  onChanged: _onSplitChanged,
                                ),
                                if (splitOwed > 0) ...[
                                  const SizedBox(height: 12),
                                  BarCreditTile(
                                    selected: _credit != null,
                                    terms: _credit,
                                    onTap: () => _pickCredit(mobile: false),
                                  ),
                                ],
                              ],
                              if (!isRoomCharge && !onCredit) ...[
                                const SizedBox(height: 20),
                                _ReceiptPhoneField(
                                  controller: _receiptPhoneController,
                                  focusNode: _receiptPhoneFocus,
                                  showError: _phoneShowError,
                                  onChanged: (v) =>
                                      _onReceiptPhoneChanged(v, tab),
                                ),
                              ],
                              if (isRoomCharge) ...[
                                const SizedBox(height: 24),
                                Text(
                                  _roomStay == null
                                      ? l10n.barPickGuestForBill
                                      : l10n.barRoomChargeNoMoney(
                                          hotelRoomChargeTarget(_roomStay!),
                                        ),
                                  style: GoogleFonts.outfit(
                                    fontSize: 13.5,
                                    height: 1.4,
                                    color: BarTokens.ink3,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ] else if (onCredit) ...[
                                const SizedBox(height: 24),
                                Text(
                                  _credit == null
                                      ? l10n.barCreditPickCustomerFirst
                                      : l10n.barCreditOwesBy(
                                          _credit!.customerName,
                                          owedLabel,
                                          barCreditDate(
                                            context,
                                            _credit!.dueDate,
                                          ),
                                        ),
                                  style: GoogleFonts.outfit(
                                    fontSize: 13.5,
                                    height: 1.4,
                                    color: BarTokens.ink3,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ] else if (_split == null &&
                                  _method == 'Cash') ...[
                                const SizedBox(height: 20),
                                Row(
                                  children: [
                                    Text(
                                      l10n.barEnterAmountTendered.toUpperCase(),
                                      style: GoogleFonts.outfit(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.55,
                                        color: BarTokens.ink3,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      l10n.barAmountDue(totalLabel),
                                      style: GoogleFonts.outfit(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: BarTokens.ink3,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(
                                      Icons.remove,
                                      size: 14,
                                      color: BarTokens.ink4,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: BarTokens.surface,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: BarTokens.blue,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _tenderController,
                                          focusNode: _tenderFocus,
                                          keyboardType: TextInputType.number,
                                          inputFormatters: [
                                            FilteringTextInputFormatter
                                                .digitsOnly,
                                          ],
                                          style: GoogleFonts.jetBrainsMono(
                                            fontSize: 32,
                                            fontWeight: FontWeight.w700,
                                            color: BarTokens.ink1,
                                            height: 1.1,
                                          ),
                                          decoration: const InputDecoration(
                                            border: InputBorder.none,
                                            isDense: true,
                                            contentPadding: EdgeInsets.zero,
                                          ),
                                          onChanged: (raw) {
                                            final parsed = double.tryParse(
                                              raw.replaceAll(',', ''),
                                            );
                                            setState(
                                              () => _tender = parsed ?? 0,
                                            );
                                          },
                                        ),
                                      ),
                                      Text(
                                        'RWF',
                                        style: GoogleFonts.jetBrainsMono(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: BarTokens.ink4,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final chip in [
                                      (label: l10n.exact, value: total),
                                      (label: '20,000', value: 20000.0),
                                      (label: '50,000', value: 50000.0),
                                      (label: '100,000', value: 100000.0),
                                    ])
                                      _QuickTenderChip(
                                        label: chip.label,
                                        onTap: () => _setTender(chip.value),
                                      ),
                                  ],
                                ),
                              ] else if (_tenders.any(
                                (t) => t.method == kMobileMoney,
                              )) ...[
                                const SizedBox(height: 24),
                                Text(
                                  l10n.barMomoPushNotice,
                                  style: GoogleFonts.outfit(
                                    fontSize: 13.5,
                                    color: BarTokens.ink3,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(28, 0, 28, 28),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                gradient: buttonLooksEnabled
                                    ? BarTokens.gradBtn
                                    : null,
                                color: buttonLooksEnabled
                                    ? null
                                    : BarTokens.surface2,
                                border: buttonLooksEnabled
                                    ? null
                                    : Border.all(color: BarTokens.line),
                                boxShadow: buttonLooksEnabled
                                    ? [
                                        BoxShadow(
                                          color: BarTokens.blue.withValues(
                                            alpha: 0.28,
                                          ),
                                          offset: const Offset(0, 6),
                                          blurRadius: 18,
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  onTap: canConfirm
                                      ? () => _confirm(
                                          ref,
                                          tab,
                                          total,
                                          lines,
                                          creditSplit: splitOwed > 0
                                              ? summary.paymentLines
                                              : null,
                                        )
                                      : null,
                                  borderRadius: BorderRadius.circular(14),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 16,
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        if (_settling)
                                          SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: buttonLooksEnabled
                                                  ? Colors.white
                                                  : BarTokens.ink4,
                                            ),
                                          )
                                        else
                                          Icon(
                                            isRoomCharge
                                                ? Icons.hotel_outlined
                                                : onCredit
                                                ? Icons.schedule_outlined
                                                : Icons.verified_user_outlined,
                                            color: buttonLooksEnabled
                                                ? Colors.white
                                                : BarTokens.ink4,
                                            size: 20,
                                          ),
                                        const SizedBox(width: 10),
                                        Text(
                                          isRoomCharge
                                              ? (_roomStay == null
                                                    ? l10n.barChargeToRoomTotal(
                                                        totalLabel,
                                                      )
                                                    : l10n.barChargeRoomTotal(
                                                        _roomStay!.roomName,
                                                        totalLabel,
                                                      ))
                                              : isCredit
                                              ? l10n.barCreditConfirm(
                                                  totalLabel,
                                                )
                                              : splitOwed > 0
                                              ? l10n.barCreditSplitConfirm(
                                                  barCreditMoney(
                                                    barSplitPaidNow(summary),
                                                  ),
                                                  owedLabel,
                                                )
                                              : l10n.barConfirmPaymentTotal(
                                                  totalLabel,
                                                ),
                                          style: GoogleFonts.outfit(
                                            color: buttonLooksEnabled
                                                ? Colors.white
                                                : BarTokens.ink4,
                                            fontWeight: FontWeight.w800,
                                            fontSize: 15.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.check_circle_outline,
                                  size: 16,
                                  color: BarTokens.ink4,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isRoomCharge
                                        ? l10n.barRoomChargeFootnote
                                        : onCredit
                                        ? l10n.barCreditFootnote
                                        : l10n.barCloseTableFootnote,
                                    style: GoogleFonts.outfit(
                                      fontSize: 12.5,
                                      height: 1.35,
                                      color: BarTokens.ink3,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Asks which guest picks up the bill, and selects the tender on a pick.
  Future<void> _pickRoom({required bool mobile}) async {
    final stay = await BarRoomCharge.pickStay(context, mobile: mobile);
    if (!mounted || stay == null) return;
    setState(() {
      _roomStay = stay;
      _method = BarRoomCharge.method;
    });
  }

  /// Asks who owes the bill and by when, and selects the tender on a pick.
  Future<void> _pickCredit({required bool mobile}) async {
    final terms = await ref.read(barCreditTermsPickerProvider)(
      context,
      mobile: mobile,
      current: _credit?.customer,
    );
    if (!mounted || terms == null) return;
    setState(() {
      _credit = terms;
      // On a split the credit row is already the tender.
      if (_split == null) _method = BarCredit.method;
    });
  }

  /// Receipts the bill to the debtor and parks it as a loan; the table frees
  /// up and the money is collected later from the Credit list. [split] is set
  /// when part of the bill is paid now: only the credit row is owed.
  Future<void> _putOnCredit(
    WidgetRef ref,
    ITransaction tab, {
    List<PaymentLineForSaleCompletion>? split,
  }) async {
    final terms = _credit;
    final table = ref.read(barModeProvider).activeTable;
    if (terms == null || table == null) return;

    setState(() => _settling = true);
    try {
      await BarCredit.putOnCredit(
        context: context,
        ref: ref,
        tab: tab,
        table: table,
        terms: terms,
        split: split,
      );
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }

  /// Moves the tab onto the folio instead of settling it. No receipt and no
  /// payment row: the guest is invoiced once, at check-out.
  Future<void> _chargeRoom(WidgetRef ref, ITransaction tab) async {
    final stay = _roomStay;
    final bar = ref.read(barModeProvider);
    final table = bar.activeTable;
    final cashier = bar.activeCashier;
    if (stay == null || table == null || cashier == null) return;

    setState(() => _settling = true);
    try {
      await BarRoomCharge.chargeTab(
        context: context,
        ref: ref,
        tab: tab,
        table: table,
        cashier: cashier,
        stay: stay,
      );
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }

  Future<void> _confirm(
    WidgetRef ref,
    ITransaction tab,
    double total,
    List<TransactionItem> lines, {
    List<PaymentLineForSaleCompletion>? creditSplit,
  }) async {
    if (_settling) return;
    if (creditSplit != null) {
      await _putOnCredit(ref, tab, split: creditSplit);
      return;
    }
    if (_split == null && _method == BarRoomCharge.method) {
      await _chargeRoom(ref, tab);
      return;
    }
    if (_split == null && _method == BarCredit.method) {
      await _putOnCredit(ref, tab);
      return;
    }
    final l10n = context.flipperL10n;
    if (!_receiptPhoneIsValid()) {
      setState(() => _phoneShowError = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.barInvalidReceiptPhone)));
      _receiptPhoneFocus.requestFocus();
      return;
    }
    setState(() => _settling = true);

    final sync = ProxyService.getStrategy(Strategy.capella);
    final summary = splitSummary(_tenders, total);
    final method = summary.primaryMethod;
    final cashReceived = summary.paid;
    final change = summary.change;
    final receiptPhone = _receiptPhoneDigits();

    try {
      ProxyService.box.writeString(
        key: 'currentSaleCustomerPhoneNumber',
        value: receiptPhone,
      );

      var txn = tab.copyWith(
        subTotal: total,
        cashReceived: cashReceived,
        customerChangeDue: change,
        paymentType: method,
        customerPhone: receiptPhone,
      );

      txn = await finalizeServiceModeSale(
        sync: sync,
        transaction: txn,
        lines: lines,
        transactionId: tab.id,
        payments: summary.paymentLines,
        receiptContext: 'receipt',
        complete: (booked) => sync.settleBarTab(
          transaction: booked,
          lines: lines,
          paymentType: method,
          cashReceived: cashReceived,
          customerChangeDue: change,
        ),
      );

      if (!mounted) return;
      final tableName = ref.read(barModeProvider).activeTable?.name ?? '';
      ref
          .read(barModeProvider.notifier)
          .afterSettle(
            tableName: tableName,
            message: l10n.barSettledToast(
              tableName,
              'RWF ${NumberFormat('#,###').format(total)}',
              barTendersLabel(l10n, summary.paymentLines, method),
            ),
          );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }
}

/// "Richard M." for the cashier chip: first name and last initial.
String _settleCashierShortName(String? full, FlipperAppLocalizations l10n) {
  if (full == null || full.trim().isEmpty) return l10n.barStaffFallback;
  final parts = full.trim().split(RegExp(r'\s+'));
  if (parts.length == 1) return parts.first;
  final last = parts.last;
  final initial = last.isNotEmpty ? last[0].toUpperCase() : '';
  return '${parts.first} $initial.';
}

class _BillSummaryCard extends StatelessWidget {
  const _BillSummaryCard({
    required this.tableName,
    required this.openedLabel,
    required this.grouped,
    required this.staff,
    required this.vat,
  });

  final String tableName;
  final String openedLabel;
  final Map<String, List<TransactionItem>> grouped;
  final List<Tenant> staff;
  final ({double subtotal, double vat, double total}) vat;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
      decoration: BoxDecoration(
        color: BarTokens.surface,
        borderRadius: BorderRadius.circular(BarTokens.radiusLg),
        border: Border.all(color: BarTokens.line),
        boxShadow: BarTokens.shadow1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  l10n.barTableRunningTab(tableName),
                  style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                    letterSpacing: -0.16,
                    color: BarTokens.ink1,
                  ),
                ),
              ),
              Text(
                openedLabel,
                style: GoogleFonts.outfit(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: BarTokens.ink3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const _DottedDivider(),
          const SizedBox(height: 18),
          ...grouped.entries.map((entry) {
            Tenant? tenant;
            for (final t in staff) {
              if (t.id == entry.key) {
                tenant = t;
                break;
              }
            }
            final fullName =
                tenant?.name ??
                entry.value.first.loggedByName ??
                l10n.barStaffFallback;
            final serverLabel = _serverLabel(fullName);
            final initials = barTenantInitials(fullName);
            final color = barColorForTenant(entry.key, staff);
            final sub = barTabTotal(entry.value);

            return Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          initials,
                          style: GoogleFonts.outfit(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.barServerName(serverLabel),
                          style: GoogleFonts.outfit(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color: BarTokens.ink2,
                          ),
                        ),
                      ),
                      Text(
                        'RWF ${NumberFormat('#,###').format(sub)}',
                        style: GoogleFonts.jetBrainsMono(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: BarTokens.ink2,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ...entry.value.map((line) {
                    final lineTotal =
                        line.price.toDouble() * line.qty.toDouble();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              '${line.qty.toInt()}× ${line.name} @ ${NumberFormat('#,###').format(line.price)}',
                              style: GoogleFonts.outfit(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: BarTokens.ink2,
                                height: 1.35,
                              ),
                            ),
                          ),
                          Text(
                            NumberFormat('#,###').format(lineTotal),
                            style: GoogleFonts.jetBrainsMono(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: BarTokens.ink1,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            );
          }),
          const Divider(height: 1, color: BarTokens.line),
          const SizedBox(height: 14),
          _TotalsRow(label: l10n.barSubtotalExclVat, amount: vat.subtotal),
          const SizedBox(height: 8),
          _TotalsRow(label: l10n.barVat18, amount: vat.vat),
          const SizedBox(height: 12),
          const Divider(height: 1, color: BarTokens.line),
          const SizedBox(height: 12),
          _TotalsRow(
            label: l10n.barTotalDue,
            amount: vat.total,
            emphasize: true,
          ),
        ],
      ),
    );
  }

  String _serverLabel(String fullName) {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.length == 1) return parts.first;
    final last = parts.last;
    final initial = last.isNotEmpty ? last[0].toUpperCase() : '';
    return '${parts.first} $initial.';
  }
}

class _TotalsRow extends StatelessWidget {
  const _TotalsRow({
    required this.label,
    required this.amount,
    this.emphasize = false,
  });

  final String label;
  final double amount;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: GoogleFonts.outfit(
              fontWeight: emphasize ? FontWeight.w800 : FontWeight.w500,
              fontSize: emphasize ? 16 : 14,
              color: BarTokens.ink1,
            ),
          ),
        ),
        Text(
          'RWF ${NumberFormat('#,###').format(amount)}',
          style: GoogleFonts.jetBrainsMono(
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
            fontSize: emphasize ? 22 : 14,
            color: emphasize ? BarTokens.blue : BarTokens.ink1,
          ),
        ),
      ],
    );
  }
}

class _PaymentMethodCard extends StatelessWidget {
  const _PaymentMethodCard({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: selected ? BarTokens.blueTint : BarTokens.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? BarTokens.blue : BarTokens.line,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 26,
                  color: selected ? BarTokens.blue : BarTokens.ink3,
                ),
                const SizedBox(height: 8),
                Text(
                  label,
                  style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: selected ? BarTokens.blue : BarTokens.ink2,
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

class _ReceiptPhoneField extends StatelessWidget {
  const _ReceiptPhoneField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.showError = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final bool showError;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.barReceiptPhoneNumber.toUpperCase(),
          style: GoogleFonts.outfit(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.55,
            color: showError ? BarTokens.lossInk : BarTokens.ink3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.barReceiptPhoneRequired,
          style: GoogleFonts.outfit(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: BarTokens.ink3,
          ),
        ),
        const SizedBox(height: 10),
        ListenableBuilder(
          listenable: focusNode,
          builder: (context, _) {
            final focused = focusNode.hasFocus;
            final borderColor = showError
                ? BarTokens.lossInk
                : (focused ? BarTokens.blue : BarTokens.line);
            return Container(
              decoration: BoxDecoration(
                color: BarTokens.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderColor,
                  width: showError || focused ? 1.5 : 1,
                ),
              ),
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Text(
                      '+250',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: BarTokens.blue,
                      ),
                    ),
                  ),
                  Container(width: 1, height: 28, color: BarTokens.line),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      focusNode: focusNode,
                      keyboardType: TextInputType.phone,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(9),
                      ],
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: BarTokens.ink1,
                      ),
                      decoration: InputDecoration(
                        hintText: '7XX XXX XXX',
                        hintStyle: GoogleFonts.jetBrainsMono(
                          fontSize: 16,
                          color: BarTokens.ink4,
                          fontWeight: FontWeight.w500,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 14,
                        ),
                      ),
                      onChanged: onChanged,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Icon(
                      Icons.phone_outlined,
                      size: 20,
                      color: BarTokens.ink4,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        if (showError) ...[
          const SizedBox(height: 6),
          Text(
            l10n.barInvalidMobileNumber,
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: BarTokens.lossInk,
            ),
          ),
        ],
      ],
    );
  }
}

class _QuickTenderChip extends StatelessWidget {
  const _QuickTenderChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: BarTokens.surface2,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: BarTokens.line),
          ),
          child: Text(
            label,
            style: GoogleFonts.outfit(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: BarTokens.ink2,
            ),
          ),
        ),
      ),
    );
  }
}

class _DottedDivider extends StatelessWidget {
  const _DottedDivider();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return CustomPaint(
          size: Size(constraints.maxWidth, 1),
          painter: _HorizontalDottedLinePainter(),
        );
      },
    );
  }
}

class _HorizontalDottedLinePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = BarTokens.lineStrong
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    const dash = 5.0;
    const gap = 5.0;
    var x = 0.0;
    final y = size.height / 2;
    while (x < size.width) {
      final end = math.min(x + dash, size.width);
      canvas.drawLine(Offset(x, y), Offset(end, y), paint);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
