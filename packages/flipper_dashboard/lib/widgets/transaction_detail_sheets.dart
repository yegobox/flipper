import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_dashboard/widgets/receipt_signed_not_printed_dialog.dart';
import 'package:flipper_dashboard/services/transaction_refund_helpers.dart';
import 'package:flipper_dashboard/services/transaction_receipt_actions_service.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_press_button.dart';
import 'package:flipper_dashboard/widgets/transaction_detail_svgs.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_hit_area.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';
import 'package:supabase_models/brick/models/transactionItem.model.dart';

// Handoff tokens aligned with transactions_details.dart
abstract final class _SheetColors {
  static const surface = Color(0xFFFFFFFF);
  static const surface2 = Color(0xFFF8F9FC);
  static const line = Color(0xFFE8ECF4);
  static const ink1 = Color(0xFF111827);
  static const ink2 = Color(0xFF374151);
  static const ink3 = Color(0xFF6B7280);
  static const ink4 = Color(0xFF9CA3AF);
  static const loss = Color(0xFFE5484D);
  static const lossInk = Color(0xFFB42318);
  static const gain = Color(0xFF16A34A);
  static const gainTint = Color(0xFFE7F6EE);
  static const blue = Color(0xFF2563EB);
}

const _refundReasons = [
  'Customer request',
  'Wrong item',
  'Damaged / faulty',
  'Duplicate charge',
  'Other',
];

/// [_refundReasons] are stored on the transaction; only the label is localized.
String _refundReasonLabel(FlipperAppLocalizations l10n, String reason) {
  switch (reason) {
    case 'Customer request':
      return l10n.refundReasonCustomerRequest;
    case 'Wrong item':
      return l10n.refundReasonWrongItem;
    case 'Damaged / faulty':
      return l10n.refundReasonDamaged;
    case 'Duplicate charge':
      return l10n.refundReasonDuplicate;
    case 'Other':
      return l10n.refundReasonOther;
    default:
      return reason;
  }
}

/// Opens the More Actions bottom sheet.
Future<void> showTransactionActionsSheet({
  required BuildContext context,
  required ITransaction transaction,
  required String referenceLabel,
  // Line items already loaded by the detail screen; passed on so a locally
  // built receipt copy does not have to re-read them.
  List<TransactionItem>? items,
  // Null when the viewer lacks Transactions edit access — the Refund row is
  // then hidden so read-only users cannot trigger a refund.
  VoidCallback? onRefund,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _TransactionActionsSheet(
      transaction: transaction,
      referenceLabel: referenceLabel,
      items: items,
      hostContext: context,
      onRefund: onRefund == null
          ? null
          : () {
              Navigator.of(ctx).pop();
              onRefund();
            },
    ),
  );
}

/// Opens the guided refund flow; returns updated transaction on success.
Future<ITransaction?> showTransactionRefundSheet({
  required BuildContext context,
  required ITransaction transaction,
  required String referenceLabel,
}) {
  return showModalBottomSheet<ITransaction?>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => _TransactionRefundSheet(
      transaction: transaction,
      referenceLabel: referenceLabel,
    ),
  );
}

class _TransactionActionsSheet extends StatelessWidget {
  const _TransactionActionsSheet({
    required this.transaction,
    required this.referenceLabel,
    required this.onRefund,
    required this.hostContext,
    this.items,
  });

  final ITransaction transaction;
  final String referenceLabel;
  final VoidCallback? onRefund;
  final BuildContext hostContext;
  final List<TransactionItem>? items;

  static final _receiptActions = TransactionReceiptActionsService();

  Future<void> _runReceiptAction(
    BuildContext sheetContext,
    Future<void> Function(
      BuildContext host,
      ITransaction tx, {
      List<TransactionItem>? items,
    })
    action,
  ) async {
    Navigator.of(sheetContext).pop();
    await action(hostContext, transaction, items: items);
  }

  @override
  Widget build(BuildContext context) {
    // No EBM PDF stored for this sale — the actions still work, they just
    // produce a locally built customer copy instead of the fiscal receipt.
    final hasFiscalPdf = (transaction.receiptFileName ?? '').trim().isNotEmpty;
    final refunded = isTransactionRefunded(transaction);
    final blockReason = refundBlockReason(transaction);
    final refundAllowed = blockReason == null;
    final l10n = context.flipperL10n;
    final refundTitle = refunded
        ? l10n.refundAlreadyRefunded
        : (!refundAllowed
              ? l10n.refundSheetUnavailable
              : l10n.refundPaymentTitle);
    final refundSubtitle = refunded
        ? l10n.refundIncomeRefunded
        : (blockReason ?? l10n.refundReturnMoney);
    return _SheetScaffold(
      fillHeight: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Center(child: _SheetHandle()),
          _SheetHeader(
            title: l10n.refundMoreActions,
            subtitle: l10n.refundIncomeReference(referenceLabel),
            onClose: () => Navigator.of(context).pop(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
            child: Column(
              children: [
                _ActionRow(
                  iconSvg: TransactionDetailSvgs.share(),
                  title: l10n.refundShareReceipt,
                  subtitle: hasFiscalPdf
                      ? l10n.refundShareReceiptSubtitle
                      : l10n.refundShareCopySubtitle,
                  onTap: () =>
                      _runReceiptAction(context, _receiptActions.shareReceipt),
                ),
                _ActionRow(
                  iconSvg: TransactionDetailSvgs.download(),
                  title: l10n.refundDownloadPdf,
                  subtitle: hasFiscalPdf
                      ? l10n.refundDownloadReceiptSubtitle
                      : l10n.refundDownloadCopySubtitle,
                  onTap: () => _runReceiptAction(
                    context,
                    _receiptActions.downloadReceipt,
                  ),
                ),
                _ActionRow(
                  iconSvg: TransactionDetailSvgs.print(),
                  title: l10n.mposPrintReceipt,
                  subtitle: l10n.refundPrintSubtitle,
                  onTap: () =>
                      _runReceiptAction(context, _receiptActions.printReceipt),
                ),
                if (onRefund != null)
                  _ActionRow(
                    iconSvg: TransactionDetailSvgs.refresh(),
                    title: refundTitle,
                    subtitle: refundSubtitle,
                    danger: true,
                    showChevron: refundAllowed,
                    enabled: refundAllowed,
                    onTap: refundAllowed ? onRefund : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _RefundStep { form, processing, done }

class _TransactionRefundSheet extends ConsumerStatefulWidget {
  const _TransactionRefundSheet({
    required this.transaction,
    required this.referenceLabel,
  });

  final ITransaction transaction;
  final String referenceLabel;

  @override
  ConsumerState<_TransactionRefundSheet> createState() =>
      _TransactionRefundSheetState();
}

class _TransactionRefundSheetState
    extends ConsumerState<_TransactionRefundSheet> {
  _RefundStep _step = _RefundStep.form;
  bool _fullRefund = true;
  String _amountText = '';
  String _reason = _refundReasons.first;
  String _method = 'cash';
  double? _completedAmount;
  bool _completedPartial = false;
  ITransaction? _completedTransaction;
  final _service = TransactionRefundService();
  late final TextEditingController _partialAmountController;

  double get _total => widget.transaction.subTotal ?? 0;

  double get _refundAmount {
    if (_fullRefund) return _total;
    final cleaned = _amountText.replaceAll(RegExp(r'[^\d.]'), '');
    // Allow at most one decimal point (e.g. "12.50").
    final parts = cleaned.split('.');
    final normalized = parts.length <= 1
        ? cleaned
        : '${parts.first}.${parts.sublist(1).join()}';
    final parsed = double.tryParse(normalized);
    return parsed ?? 0;
  }

  bool get _amountOver => !_fullRefund && _refundAmount > _total + 0.001;

  bool get _canSubmit => _refundAmount > 0 && !_amountOver && _total > 0;

  @override
  void initState() {
    super.initState();
    _amountText = _total == _total.roundToDouble()
        ? _total.round().toString()
        : _total.toStringAsFixed(2);
    _partialAmountController = TextEditingController(text: _amountText);
  }

  @override
  void dispose() {
    _partialAmountController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() => _step = _RefundStep.processing);

    try {
      _service.validateCanRefund(widget.transaction);
      // An EBM refund goes to RRA whether or not the branch is VAT-registered.
      // Read strictly: an unreadable status blocks the refund rather than
      // completing it locally without an RRA refund receipt.
      final ebmOn = await _service.requireEbmStatus(loadEbmOn);
      final result = await _service.execute(
        request: TransactionRefundRequest(
          transaction: widget.transaction,
          refundAmount: _refundAmount,
          reason: _reason,
          method: _method,
        ),
        ebmOn: ebmOn,
        context: context,
        requestPurchaseCode: () =>
            TransactionRefundService.showPurchaseCodeDialog(context),
      );
      if (!mounted) return;
      setState(() {
        _step = _RefundStep.done;
        _completedAmount = result.refundAmount;
        _completedPartial = result.partial;
        _completedTransaction = result.transaction;
      });
      // The refund is done; only its receipt failed to print. Print again
      // prints the refund RRA signed, never a second one.
      final notPrinted = result.notPrinted;
      if (notPrinted != null) {
        await showReceiptSignedNotPrintedDialog(
          context,
          printAgain: () =>
              _service.printSignedReceiptAgain(widget.transaction, notPrinted),
        );
      }
    } catch (e) {
      if (!mounted) return;
      toast(e.toString(), tone: FlipperMessageTone.error);
      setState(() => _step = _RefundStep.form);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currency = ProxyService.box.defaultCurrency();
    final money = NumberFormat('#,###');
    final l10n = context.flipperL10n;

    if (_step == _RefundStep.processing) {
      return _SheetScaffold(
        fillHeight: true,
        child: _RefundProcessingOverlay(
          currency: currency,
          refundAmount: _refundAmount,
          reason: _refundReasonLabel(l10n, _reason),
          referenceLabel: widget.referenceLabel,
          reduceMotion: MediaQuery.disableAnimationsOf(context),
        ),
      );
    }
    if (_step == _RefundStep.done) {
      return _SheetScaffold(
        fillHeight: true,
        child: _RefundDoneOverlay(
          amount: _completedAmount ?? _refundAmount,
          currency: currency,
          method: _method,
          partial: _completedPartial,
          reduceMotion: MediaQuery.disableAnimationsOf(context),
          onDone: () => Navigator.of(context).pop(
            _completedTransaction ??
                widget.transaction.copyWith(
                  isRefunded: true,
                  refundedAmount: _completedAmount ?? _refundAmount,
                  refundReason: _reason,
                  refundMethod: _method,
                  status: _completedPartial ? 'partially_refunded' : 'refunded',
                ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: _SheetScaffold(
        fillHeight: true,
        child: Column(
          mainAxisSize: MainAxisSize.max,
          children: [
            const Center(child: _SheetHandle()),
            _SheetHeader(
              title: l10n.refundPaymentTitle,
              subtitle: l10n.refundReturnMoneyFor(widget.referenceLabel),
              onClose: () => Navigator.of(context).pop(),
              showBack: true,
              onBack: () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _sectionLabel('1 · ${l10n.refundHowMuch}'),
                    Row(
                      children: [
                        Expanded(
                          child: _RefundSegment(
                            selected: _fullRefund,
                            title: l10n.refundFull,
                            detail: '$currency ${money.format(_total.round())}',
                            onTap: () => setState(() {
                              _fullRefund = true;
                              _amountText = _total.round().toString();
                              _partialAmountController.text = _amountText;
                            }),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: _RefundSegment(
                            selected: !_fullRefund,
                            title: l10n.refundPartial,
                            detail: l10n.refundChooseAmount,
                            onTap: () => setState(() => _fullRefund = false),
                          ),
                        ),
                      ],
                    ),
                    if (!_fullRefund) ...[
                      const SizedBox(height: 10),
                      _PartialAmountField(
                        currency: currency,
                        controller: _partialAmountController,
                        onChanged: (v) => setState(() => _amountText = v),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(
                          top: 7,
                          left: 2,
                          right: 2,
                        ),
                        child: Text(
                          _amountOver
                              ? l10n.refundCannotExceed(
                                  '$currency ${money.format(_total.round())}',
                                )
                              : l10n.refundUpToAvailable(
                                  '$currency ${money.format(_total.round())}',
                                ),
                          style: GoogleFonts.outfit(
                            fontSize: 12,
                            fontWeight: _amountOver
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: _amountOver
                                ? _SheetColors.loss
                                : _SheetColors.ink3,
                          ),
                        ),
                      ),
                    ],
                    _sectionLabel('2 · ${l10n.refundReasonLabel}'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _refundReasons.map((r) {
                        return _ReasonChip(
                          label: _refundReasonLabel(l10n, r),
                          selected: _reason == r,
                          onTap: () => setState(() => _reason = r),
                        );
                      }).toList(),
                    ),
                    _sectionLabel('3 · ${l10n.refundTo}'),
                    Row(
                      children: [
                        Expanded(
                          child: _RefundSegment(
                            selected: _method == 'cash',
                            title: l10n.cash,
                            detail: l10n.refundHandBackNow,
                            onTap: () => setState(() => _method = 'cash'),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: _RefundSegment(
                            selected: _method == 'momo',
                            title: 'MoMo',
                            detail: l10n.refundSendToPhone,
                            onTap: () => setState(() => _method = 'momo'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _RefundSummary(
                      currency: currency,
                      original: _total,
                      reason: _refundReasonLabel(l10n, _reason),
                      refundAmount: _refundAmount,
                    ),
                    const SizedBox(height: 18),
                    _RefundConfirmButton(
                      enabled: _canSubmit,
                      label: l10n.refundAmountButton(
                        '$currency ${money.format(_refundAmount.round())}',
                      ),
                      onPressed: _submit,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({required this.child, this.fillHeight = false});

  final Widget child;
  final bool fillHeight;

  @override
  Widget build(BuildContext context) {
    final body = fillHeight
        ? SizedBox(
            width: double.infinity,
            height: MediaQuery.sizeOf(context).height * 0.9,
            child: child,
          )
        : child;

    return Container(
      decoration: const BoxDecoration(
        color: _SheetColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SafeArea(top: false, child: body),
    );
  }
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.title,
    required this.subtitle,
    required this.onClose,
    this.showBack = false,
    this.onBack,
  });

  final String title;
  final String subtitle;
  final VoidCallback onClose;
  final bool showBack;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
      child: Row(
        children: [
          if (showBack)
            _IconCircleButton(
              onPressed: onBack ?? onClose,
              child: TransactionDetailSvgs.icon(
                TransactionDetailSvgs.chevronLeft(),
                size: 18,
                color: _SheetColors.ink1,
              ),
            ),
          if (showBack) const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.outfit(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: _SheetColors.ink1,
                  ),
                ),
                Text(
                  subtitle,
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    color: _SheetColors.ink3,
                  ),
                ),
              ],
            ),
          ),
          _IconCircleButton(
            onPressed: onClose,
            child: TransactionDetailSvgs.icon(
              TransactionDetailSvgs.closeX(),
              size: 18,
              color: _SheetColors.ink2,
            ),
          ),
        ],
      ),
    );
  }
}

class _IconCircleButton extends StatelessWidget {
  const _IconCircleButton({required this.onPressed, required this.child});

  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 34dp circle drawn, 48dp hit area: taps just outside the circle still
    // land, and the ripple stays on the circle.
    return MposHitArea(
      onTap: onPressed,
      child: Material(
        color: _SheetColors.surface2,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(width: 34, height: 34, child: Center(child: child)),
        ),
      ),
    );
  }
}

class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 4,
      margin: const EdgeInsets.only(top: 10, bottom: 4),
      decoration: BoxDecoration(
        color: _SheetColors.line,
        borderRadius: BorderRadius.circular(999),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.iconSvg,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.danger = false,
    this.showChevron = true,
    this.enabled = true,
  });

  final String iconSvg;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool danger;
  final bool showChevron;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final icBg = danger ? const Color(0xFFFDECEC) : _SheetColors.surface2;
    final icColor = danger ? _SheetColors.loss : _SheetColors.ink2;
    final icBorder = danger ? const Color(0xFFF8D4D4) : _SheetColors.line;

    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: icBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: icBorder),
                  ),
                  child: Center(
                    child: TransactionDetailSvgs.icon(
                      iconSvg,
                      size: 20,
                      color: icColor,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: danger
                              ? _SheetColors.lossInk
                              : _SheetColors.ink1,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          fontSize: 12.5,
                          color: _SheetColors.ink3,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showChevron)
                  TransactionDetailSvgs.icon(
                    TransactionDetailSvgs.chevronRight(),
                    size: 18,
                    color: _SheetColors.ink4,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _sectionLabel(String text) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
    child: Text(
      text.toUpperCase(),
      style: GoogleFonts.outfit(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.03 * 12,
        color: _SheetColors.ink3,
      ),
    ),
  );
}

class _RefundSegment extends StatelessWidget {
  const _RefundSegment({
    required this.selected,
    required this.title,
    required this.detail,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? const Color(0xFFFEF4F4) : _SheetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? _SheetColors.loss : _SheetColors.line,
          width: 1.5,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: GoogleFonts.outfit(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? _SheetColors.lossInk : _SheetColors.ink1,
                ),
              ),
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FlipperFonts.mono(
                  fontSize: 12,
                  color: _SheetColors.ink3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PartialAmountField extends StatelessWidget {
  const _PartialAmountField({
    required this.currency,
    required this.controller,
    required this.onChanged,
  });

  final String currency;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 58,
      decoration: BoxDecoration(
        color: _SheetColors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _SheetColors.line, width: 1.5),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15),
            decoration: const BoxDecoration(
              border: Border(right: BorderSide(color: _SheetColors.line)),
            ),
            child: Text(
              currency,
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: _SheetColors.ink3,
              ),
            ),
          ),
          Expanded(
            child: TextField(
              autofocus: true,
              keyboardType: TextInputType.number,
              controller: controller,
              style: FlipperFonts.mono(
                fontSize: 21,
                fontWeight: FontWeight.w700,
              ),
              decoration: const InputDecoration(
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(horizontal: 14),
                hintText: '0',
              ),
              onChanged: (v) {
                // Keep digits and a single decimal point (partial refund amounts).
                final cleaned = v.replaceAll(RegExp(r'[^\d.]'), '');
                final parts = cleaned.split('.');
                final normalized = parts.length <= 1
                    ? cleaned
                    : '${parts.first}.${parts.sublist(1).join()}';
                onChanged(normalized);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ReasonChip extends StatelessWidget {
  const _ReasonChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? const Color(0xFFFEF4F4) : _SheetColors.surface,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? _SheetColors.loss : _SheetColors.line,
          width: 1.5,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Text(
            label,
            style: GoogleFonts.outfit(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: selected ? _SheetColors.lossInk : _SheetColors.ink2,
            ),
          ),
        ),
      ),
    );
  }
}

class _RefundSummary extends StatelessWidget {
  const _RefundSummary({
    required this.currency,
    required this.original,
    required this.reason,
    required this.refundAmount,
  });

  final String currency;
  final double original;
  final String reason;
  final double refundAmount;

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,###');
    final l10n = context.flipperL10n;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _SheetColors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _SheetColors.line),
      ),
      child: Column(
        children: [
          _summaryRow(
            l10n.refundOriginalPayment,
            '$currency ${money.format(original.round())}',
          ),
          _summaryRow(l10n.refundReasonLabel, reason, mono: false),
          const Divider(height: 16),
          _summaryRow(
            l10n.refundAmountLabel,
            '$currency ${money.format(refundAmount.round())}',
            big: true,
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String k, String v, {bool mono = true, bool big = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              k,
              style: GoogleFonts.outfit(
                fontSize: big ? 15 : 13,
                fontWeight: big ? FontWeight.w700 : FontWeight.w500,
                color: big ? _SheetColors.ink1 : _SheetColors.ink2,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              v,
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: (mono ? FlipperFonts.mono : GoogleFonts.outfit)(
                fontSize: big ? 20 : 14,
                fontWeight: FontWeight.w700,
                color: big ? _SheetColors.loss : _SheetColors.ink1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RefundConfirmButton extends StatelessWidget {
  const _RefundConfirmButton({
    required this.enabled,
    required this.label,
    required this.onPressed,
  });

  final bool enabled;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        height: 56,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          gradient: enabled
              ? const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFEF5350), Color(0xFFD93A3F)],
                )
              : null,
          color: enabled ? null : _SheetColors.ink4.withValues(alpha: 0.4),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: const Color(0xFFD93A3F).withValues(alpha: 0.5),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                    spreadRadius: -8,
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? onPressed : null,
            borderRadius: BorderRadius.circular(15),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TransactionDetailSvgs.icon(
                      TransactionDetailSvgs.refresh(),
                      size: 18,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 9),
                    Text(
                      label,
                      maxLines: 1,
                      style: GoogleFonts.outfit(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Handoff-style ring spinner (`.tx-spinner` / `txspin`).
class _RefundRingSpinner extends StatelessWidget {
  const _RefundRingSpinner({this.reduceMotion = false});

  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      height: 42,
      child: CircularProgressIndicator(
        strokeWidth: 3.5,
        backgroundColor: _SheetColors.line,
        color: _SheetColors.loss,
        strokeCap: StrokeCap.round,
      ),
    );
  }
}

class _RefundProcessingOverlay extends StatefulWidget {
  const _RefundProcessingOverlay({
    required this.currency,
    required this.refundAmount,
    required this.reason,
    required this.referenceLabel,
    this.reduceMotion = false,
  });

  final String currency;
  final double refundAmount;
  final String reason;
  final String referenceLabel;
  final bool reduceMotion;

  @override
  State<_RefundProcessingOverlay> createState() =>
      _RefundProcessingOverlayState();
}

class _RefundProcessingOverlayState extends State<_RefundProcessingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fadeController;
  late final Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..forward();
    _fade = CurvedAnimation(parent: _fadeController, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,###');
    final amountLabel =
        '${widget.currency} ${money.format(widget.refundAmount.round())}';

    return FadeTransition(
      opacity: _fade,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: 0.86),
              const Color(0xFFF4F6FB).withValues(alpha: 0.92),
            ],
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 34),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _SheetColors.surface,
                    border: Border.all(color: _SheetColors.line),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Center(
                    child: _RefundRingSpinner(
                      reduceMotion: widget.reduceMotion,
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  context.flipperL10n.refundProcessing,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: _SheetColors.ink1,
                    letterSpacing: -0.02,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  amountLabel,
                  style: FlipperFonts.mono(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: _SheetColors.loss,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.reason,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _SheetColors.ink2,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  widget.referenceLabel,
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: _SheetColors.ink3,
                  ),
                ),
                const SizedBox(height: 20),
                _RefundProgressSteps(reduceMotion: widget.reduceMotion),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RefundProgressSteps extends StatefulWidget {
  const _RefundProgressSteps({this.reduceMotion = false});

  final bool reduceMotion;

  @override
  State<_RefundProgressSteps> createState() => _RefundProgressStepsState();
}

class _RefundProgressStepsState extends State<_RefundProgressSteps> {
  int _activeStep = 0;

  static const _stepCount = 3;

  List<String> _stepLabels(FlipperAppLocalizations l10n) => [
    l10n.refundStepValidating,
    l10n.refundStepRestoringStock,
    l10n.refundStepSavingRecords,
  ];

  @override
  void initState() {
    super.initState();
    if (widget.reduceMotion) return;
    _advance();
  }

  Future<void> _advance() async {
    for (var i = 1; i < _stepCount; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (!mounted) return;
      setState(() => _activeStep = i);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _SheetColors.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _SheetColors.line),
      ),
      child: Column(
        children: [
          for (var i = 0; i < _stepCount; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _RefundProgressStepRow(
              label: _stepLabels(context.flipperL10n)[i],
              state: i < _activeStep
                  ? _RefundStepState.done
                  : i == _activeStep
                  ? _RefundStepState.active
                  : _RefundStepState.pending,
            ),
          ],
        ],
      ),
    );
  }
}

enum _RefundStepState { pending, active, done }

class _RefundProgressStepRow extends StatelessWidget {
  const _RefundProgressStepRow({required this.label, required this.state});

  final String label;
  final _RefundStepState state;

  @override
  Widget build(BuildContext context) {
    final isDone = state == _RefundStepState.done;
    final isActive = state == _RefundStepState.active;

    return Row(
      children: [
        SizedBox(
          width: 22,
          height: 22,
          child: isDone
              ? Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _SheetColors.gainTint,
                  ),
                  child: TransactionDetailSvgs.icon(
                    TransactionDetailSvgs.check(),
                    size: 13,
                    color: _SheetColors.gain,
                  ),
                )
              : isActive
              ? Padding(
                  padding: const EdgeInsets.all(2),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      backgroundColor: _SheetColors.line,
                      color: _SheetColors.loss,
                      strokeCap: StrokeCap.round,
                    ),
                  ),
                )
              : Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: _SheetColors.line, width: 1.5),
                  ),
                ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: GoogleFonts.outfit(
              fontSize: 13.5,
              fontWeight: isActive || isDone
                  ? FontWeight.w600
                  : FontWeight.w500,
              color: isActive
                  ? _SheetColors.ink1
                  : isDone
                  ? _SheetColors.ink2
                  : _SheetColors.ink4,
            ),
          ),
        ),
      ],
    );
  }
}

class _RefundDoneOverlay extends StatefulWidget {
  const _RefundDoneOverlay({
    required this.amount,
    required this.currency,
    required this.method,
    required this.partial,
    required this.onDone,
    this.reduceMotion = false,
  });

  final double amount;
  final String currency;
  final String method;
  final bool partial;
  final VoidCallback onDone;
  final bool reduceMotion;

  @override
  State<_RefundDoneOverlay> createState() => _RefundDoneOverlayState();
}

class _RefundDoneOverlayState extends State<_RefundDoneOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<double> _checkScale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.reduceMotion ? 220 : 520),
    );
    _fade = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0, 0.35, curve: Curves.easeOut),
    );
    _checkScale = CurvedAnimation(
      parent: _controller,
      curve: Interval(
        0.15,
        1,
        curve: widget.reduceMotion ? Curves.easeOutCubic : Curves.elasticOut,
      ),
    );
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,###');
    final l10n = context.flipperL10n;
    final methodLabel = widget.method == 'momo'
        ? 'MoMo'
        : l10n.refundMethodCashLower;
    final amountLabel =
        '${widget.currency} ${money.format(widget.amount.round())}';

    return FadeTransition(
      opacity: _fade,
      child: ColoredBox(
        color: _SheetColors.surface,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 34),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: _checkScale,
                  child: Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: _SheetColors.gainTint,
                      borderRadius: BorderRadius.circular(30),
                    ),
                    child: Center(
                      child: TransactionDetailSvgs.icon(
                        TransactionDetailSvgs.check(),
                        size: 48,
                        color: _SheetColors.gain,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  l10n.refundCompleted,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.02,
                    color: _SheetColors.ink1,
                  ),
                ),
                const SizedBox(height: 10),
                Text.rich(
                  TextSpan(
                    style: GoogleFonts.outfit(
                      fontSize: 14.5,
                      height: 1.5,
                      color: _SheetColors.ink2,
                    ),
                    children: [
                      TextSpan(
                        text: amountLabel,
                        style: FlipperFonts.mono(
                          fontWeight: FontWeight.w700,
                          color: _SheetColors.loss,
                        ),
                      ),
                      TextSpan(text: ' ${l10n.refundDoneSuffix(methodLabel)}'),
                    ],
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 28),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: MposPressButton(
                      pressScale: 0.985,
                      onPressed: widget.onDone,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(15),
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF3B82F6), Color(0xFF2563EB)],
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: _SheetColors.blue.withValues(alpha: 0.35),
                              blurRadius: 16,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Center(
                          child: Text(
                            l10n.done,
                            style: GoogleFonts.outfit(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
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

/// Minimal press-scale for Done button (matches transaction detail).
