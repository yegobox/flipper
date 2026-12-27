import 'package:flipper_localize/flipper_localize.dart';
import 'dart:async';

import 'package:flipper_dashboard/RefundReasonForm.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/exchange/sale_exchange_flow.dart';
import 'package:flipper_dashboard/services/sale_exchange_service.dart';
import 'package:flipper_dashboard/data_view_reports/DynamicDataSource.dart';
import 'package:flipper_dashboard/services/transaction_refund_helpers.dart';
import 'package:flipper_dashboard/services/transaction_refund_service.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/providers/access_provider.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_services/setting_service.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/payment_methods.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_dashboard/widgets/receipt_signed_not_printed_dialog.dart';
import 'package:flipper_dashboard/widgets/transaction_detail_svgs.dart';
import 'package:flipper_dashboard/widgets/sale_line_items.dart';
import 'package:flipper_models/helpers/receipt_signed_not_printed.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:talker_flutter/talker_flutter.dart';

abstract final class _PreviewColors {
  static const surface = Color(0xFFFFFFFF);
  static const surface2 = Color(0xFFF8F9FC);
  static const line = Color(0xFFE8ECF4);
  static const ink1 = Color(0xFF111827);
  static const ink2 = Color(0xFF374151);
  static const ink3 = Color(0xFF6B7280);
  static const ink4 = Color(0xFF9CA3AF);
  static const gain = Color(0xFF16A34A);
  static const gainInk = Color(0xFF15803D);
  static const gainTint = Color(0xFFE7F6EE);
  static const loss = Color(0xFFE5484D);
  static const lossInk = Color(0xFFB42318);
  static const lossTint = Color(0xFFFEECEC);
  static const pendingTint = Color(0xFFFCEFD6);
  static const pendingInk = Color(0xFFB7791F);
  static const pendingDot = Color(0xFFD97706);
  static const blueTint = Color(0xFFEFF6FF);
  static const blue = Color(0xFF2563EB);
}

/// Amounts and ids: the app font with even-width digits, like
/// [PosTokens.posMonoStyle], not a monospace face.
TextStyle _figures({
  double? fontSize,
  FontWeight? fontWeight,
  Color? color,
  double? letterSpacing,
  double? height,
}) => TextStyle(
  fontSize: fontSize,
  fontWeight: fontWeight,
  color: color,
  letterSpacing: letterSpacing,
  height: height,
  fontFeatures: const [FontFeature.tabularFigures()],
);

class _PreviewStatus {
  const _PreviewStatus({
    required this.label,
    required this.background,
    required this.foreground,
    required this.dot,
  });

  final String label;
  final Color background;
  final Color foreground;
  final Color dot;
}

class Refund extends StatefulHookConsumerWidget {
  const Refund({
    super.key,
    required this.refundAmount,
    required this.transactionId,
    required this.currency,
    this.transaction,
  });

  final double refundAmount;
  final String transactionId;
  final String? currency;
  final ITransaction? transaction;

  @override
  ConsumerState<Refund> createState() => _RefundState();
}

class _RefundState extends ConsumerState<Refund> {
  bool isRefundProcessing = false;
  bool isPrintingCopy = false;
  bool _refundBlocked = false;
  final talker = TalkerFlutter.init();
  late final _refundService = TransactionRefundService(talker: talker);

  ITransaction? get _transaction => widget.transaction;

  bool get _refundUnavailable =>
      _refundBlocked ||
      (_transaction != null && !canRefundTransaction(_transaction!));

  String get _refundUnavailableLabel {
    final tx = _transaction;
    if (tx == null) return context.flipperL10n.refundUnavailable;
    if (isTransactionRefunded(tx) || _refundBlocked) {
      return context.flipperL10n.refunded;
    }
    return refundBlockReason(tx) ?? context.flipperL10n.refundUnavailable;
  }

  String get _currency =>
      widget.currency ?? ref.read(branchServicesProvider).box.defaultCurrency();

  /// Item exchange is offered beside refund when the business turned it on,
  /// the sale can be exchanged and the user may edit transactions.
  bool get _canExchange {
    final tx = _transaction;
    if (tx == null || _refundBlocked) return false;
    if (!locator<SettingsService>().enableSaleExchange) return false;
    if (SaleExchangeService.blockReason(tx) != null) return false;
    return ref.read(
      featureAccessProvider(
        userId: ref.read(branchServicesProvider).box.getUserId() ?? '',
        featureName: AppFeature.Transactions,
      ),
    );
  }

  Future<void> _onExchangeTap(BuildContext context) async {
    final result = await showSaleExchangeFlow(
      context,
      transaction: _transaction!,
      currency: _currency,
    );
    if (result != null && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tx = _transaction;
    final amountText = NumberFormat('#,##0.00').format(widget.refundAmount);
    final taxAmount = tx != null ? TransactionSummaryTax.taxColumn(tx) : 0.0;
    final taxText = NumberFormat('#,##0.00').format(taxAmount);
    final l10n = context.flipperL10n;
    final status = _statusFor(l10n, tx);
    final subtitle = _subtitleFor(l10n, tx);
    final shortId = _shortTransactionId(widget.transactionId);

    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        child: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PreviewHeader(
                status: status,
                onClose: () => Navigator.of(context).pop(),
              ),
              const SizedBox(height: 20),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                  color: _PreviewColors.ink3,
                ),
              ),
              const SizedBox(height: 16),
              _AmountHero(currency: _currency, amount: amountText),
              const SizedBox(height: 16),
              _TransactionIdPill(
                shortId: shortId,
                transactionId: widget.transactionId,
              ),
              const SizedBox(height: 20),
              _PaymentBreakdown(
                transactionId: widget.transactionId,
                currency: _currency,
                customerLabel: tx == null
                    ? null
                    : transactionReportCustomerLabel(tx),
                fallbackMethod: tx?.paymentType,
                fallbackAmount: tx?.cashReceived ?? tx?.subTotal,
              ),
              const SizedBox(height: 20),
              SaleLineItems(
                transactionId: widget.transactionId,
                fallbackTransactionId: saleLinesFallbackId(tx),
                currency: _currency,
              ),
              const SizedBox(height: 24),
              RefundReasonForm(enabled: !_refundUnavailable),
              const SizedBox(height: 20),
              _FinancialBreakdown(
                currency: _currency,
                taxAmount: taxText,
                refundAmount: amountText,
              ),
              const SizedBox(height: 24),
              _RefundActionButton(
                label: _refundUnavailable
                    ? _refundUnavailableLabel
                    : l10n.refundWithAmount('$_currency $amountText'),
                busy: isRefundProcessing,
                enabled: !_refundUnavailable,
                onTap: () => _onRefundTap(context),
              ),
              if (_canExchange) ...[
                const SizedBox(height: 12),
                _ExchangeButton(onTap: () => _onExchangeTap(context)),
              ],
              const SizedBox(height: 12),
              _PrintCopyButton(
                busy: isPrintingCopy,
                onTap: () => _onPrintCopyTap(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _onRefundTap(BuildContext context) async {
    if (_refundUnavailable || isRefundProcessing) return;

    setState(() => isRefundProcessing = true);
    try {
      final tx = _transaction!;
      _refundService.validateCanRefund(tx);

      if (await _refundService.needsPurchaseCodeFor(tx)) {
        if (!context.mounted) return;
        final ok = await TransactionRefundService.showPurchaseCodeDialog(
          context,
        );
        if (!ok) return;
      }

      final ReceiptSignedNotPrintedException? notPrinted;
      if (tx.receiptType == 'TS') {
        notPrinted = await _refundService.executeLegacyFullRefund(
          transaction: tx,
          refundAmount: widget.refundAmount,
          receiptType: 'TR',
        );
      } else if (tx.receiptType == 'PS') {
        toast(
          FlipperL10n.current.refundProformaNotRefundable,
          tone: FlipperMessageTone.warning,
        );
        return;
      } else if (tx.receiptType == 'NS') {
        notPrinted = await _refundService.executeLegacyFullRefund(
          transaction: tx,
          refundAmount: widget.refundAmount,
          receiptType: 'NR',
        );
      } else if (tx.receiptType == 'CS') {
        notPrinted = await _refundService.executeLegacyFullRefund(
          transaction: tx,
          refundAmount: widget.refundAmount,
          receiptType: 'CR',
        );
      } else {
        toast(
          FlipperL10n.current.refundReceiptCannotBeRefunded,
          tone: FlipperMessageTone.warning,
        );
        return;
      }

      if (mounted) setState(() => _refundBlocked = true);
      if (notPrinted != null) await _offerPrintAgain(context, tx, notPrinted);
    } catch (e, s) {
      toast(e.toString(), tone: FlipperMessageTone.error);
      talker.error(s);
    } finally {
      if (mounted) setState(() => isRefundProcessing = false);
    }
  }

  Future<void> _onPrintCopyTap(BuildContext context) async {
    // Every copy is a new receipt signed at RRA: one tap, one copy. The button
    // is busy from the first tap, before the purchase code lookup, which used
    // to leave a window where a second tap signed a second copy.
    if (isPrintingCopy) return;
    final tx = _transaction!;
    if (tx.receiptType == 'TS') {
      toast(
        context.flipperL10n.refundNoCopyToPrint,
        tone: FlipperMessageTone.warning,
      );
      return;
    }

    setState(() => isPrintingCopy = true);
    try {
      if (await _refundService.needsPurchaseCodeFor(tx)) {
        if (!context.mounted) return;
        final ok = await TransactionRefundService.showPurchaseCodeDialog(
          context,
        );
        if (!ok) return;
      }

      final ReceiptSignedNotPrintedException? notPrinted;
      if (tx.receiptType == 'PS') {
        notPrinted = await _refundService.handleReceiptCopy(
          transaction: tx,
          filterType: isTransactionRefunded(tx) ? FilterType.PR : FilterType.CP,
        );
      } else {
        notPrinted = await _refundService.handleReceiptCopy(
          transaction: tx,
          filterType: isTransactionRefunded(tx) ? FilterType.CR : FilterType.CS,
        );
      }
      if (notPrinted != null) await _offerPrintAgain(context, tx, notPrinted);
    } catch (e, s) {
      toast(e.toString(), tone: FlipperMessageTone.error);
      talker.error(s);
    } finally {
      if (mounted) setState(() => isPrintingCopy = false);
    }
  }

  /// RRA signed [signed] but it did not print: offer Print again, which
  /// prints that receipt and never signs another.
  Future<void> _offerPrintAgain(
    BuildContext context,
    ITransaction tx,
    ReceiptSignedNotPrintedException signed,
  ) async {
    if (!context.mounted) {
      toast(
        FlipperL10n.current.receiptSignedNotPrinted,
        tone: FlipperMessageTone.warning,
      );
      return;
    }
    await showReceiptSignedNotPrintedDialog(
      context,
      printAgain: () => _refundService.printSignedReceiptAgain(tx, signed),
    );
  }
}

class _PreviewHeader extends StatelessWidget {
  const _PreviewHeader({required this.status, required this.onClose});

  final _PreviewStatus status;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          context.flipperL10n.refundTransactionTitle,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: _PreviewColors.ink1,
          ),
        ),
        const SizedBox(width: 10),
        _StatusBadge(status: status),
        const Spacer(),
        _IconCircleButton(
          onPressed: onClose,
          child: TransactionDetailSvgs.icon(
            TransactionDetailSvgs.closeX(),
            size: 18,
            color: _PreviewColors.ink2,
          ),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final _PreviewStatus status;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.only(left: 10, right: 12),
      decoration: BoxDecoration(
        color: status.background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: status.dot,
              boxShadow: [
                BoxShadow(
                  color: status.dot.withValues(alpha: 0.18),
                  blurRadius: 0,
                  spreadRadius: 3,
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          Text(
            status.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: status.foreground,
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
    return Material(
      color: _PreviewColors.surface2,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(width: 34, height: 34, child: Center(child: child)),
      ),
    );
  }
}

class _AmountHero extends StatelessWidget {
  const _AmountHero({required this.currency, required this.amount});

  final String currency;
  final String amount;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            currency,
            style: _figures(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: _PreviewColors.ink3,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            amount,
            style: _figures(
              fontSize: 48,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.03,
              color: _PreviewColors.ink1,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class _TransactionIdPill extends StatefulWidget {
  const _TransactionIdPill({
    required this.shortId,
    required this.transactionId,
  });

  final String shortId;
  final String transactionId;

  @override
  State<_TransactionIdPill> createState() => _TransactionIdPillState();
}

class _TransactionIdPillState extends State<_TransactionIdPill> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.transactionId));
    if (!mounted) return;
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: _copied ? _PreviewColors.gainTint : _PreviewColors.surface2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: _copied
              ? _PreviewColors.gain.withValues(alpha: 0.45)
              : _PreviewColors.line,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: _copy,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  child: Text(
                    _copied
                        ? context.flipperL10n.refundCopied
                        : context.flipperL10n.transactionId,
                    key: ValueKey(_copied),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _copied
                          ? _PreviewColors.gainInk
                          : _PreviewColors.ink3,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.shortId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _figures(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _copied
                          ? _PreviewColors.gainInk
                          : _PreviewColors.ink2,
                    ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  transitionBuilder: (child, animation) {
                    return ScaleTransition(scale: animation, child: child);
                  },
                  child: Icon(
                    _copied ? Icons.check_rounded : Icons.copy_rounded,
                    key: ValueKey(_copied),
                    size: 18,
                    color: _copied ? _PreviewColors.gain : _PreviewColors.ink3,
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

/// Per-tender breakdown for the transaction, including the optional payer name
/// captured at checkout for MoMo / bank lines.
///
/// The customer attached to a sale and the person whose account the money came
/// from are usually the same, so the payer is surfaced only when it was
/// recorded, and flagged only when it actually differs from the customer.
class _PaymentBreakdown extends StatefulWidget {
  const _PaymentBreakdown({
    required this.transactionId,
    required this.currency,
    required this.customerLabel,
    required this.fallbackMethod,
    required this.fallbackAmount,
  });

  final String transactionId;
  final String currency;

  /// Customer on the transaction, already resolved to name → phone → '—'.
  final String? customerLabel;

  /// Used when no tender rows exist (older sales, or a receipt written before
  /// per-payment records were kept).
  final String? fallbackMethod;
  final double? fallbackAmount;

  @override
  State<_PaymentBreakdown> createState() => _PaymentBreakdownState();
}

class _PaymentBreakdownState extends State<_PaymentBreakdown> {
  late Future<List<TransactionPaymentRecord>> _future;

  @override
  void initState() {
    super.initState();
    _future = _loadPayments();
  }

  @override
  void didUpdateWidget(covariant _PaymentBreakdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transactionId != widget.transactionId) {
      _future = _loadPayments();
    }
  }

  Future<List<TransactionPaymentRecord>> _loadPayments() async {
    try {
      // Capella explicitly: the default strategy is empty off-web in report
      // contexts, which would silently render an empty breakdown.
      final records = await ProxyService.getStrategy(
        Strategy.capella,
      ).getPaymentType(transactionId: widget.transactionId);
      return List<TransactionPaymentRecord>.from(records);
    } catch (_) {
      return const <TransactionPaymentRecord>[];
    }
  }

  bool _payerDiffersFromCustomer(String payer) {
    final customer = widget.customerLabel?.trim();
    if (customer == null || customer.isEmpty || customer == '—') return true;
    return payer.trim().toLowerCase() != customer.toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<TransactionPaymentRecord>>(
      future: _future,
      builder: (context, snap) {
        final loading = snap.connectionState != ConnectionState.done;
        final records = snap.data ?? const <TransactionPaymentRecord>[];

        final lines = <Widget>[];
        if (widget.customerLabel != null) {
          lines.add(
            _BreakdownRow(
              label: context.flipperL10n.customer,
              value: widget.customerLabel!,
            ),
          );
        }

        if (loading) {
          lines.add(
            _BreakdownRow(label: context.flipperL10n.payments, value: '…'),
          );
        } else if (records.isEmpty) {
          final method = (widget.fallbackMethod ?? '').trim();
          lines.add(
            _BreakdownRow(
              label: method.isEmpty
                  ? context.flipperL10n.payment
                  : method.toUpperCase(),
              value:
                  '${widget.currency} '
                  '${NumberFormat('#,##0.00').format(widget.fallbackAmount ?? 0)}',
            ),
          );
        } else {
          for (final record in records) {
            final method =
                (record.paymentMethod ?? context.flipperL10n.dashUnknown)
                    .toUpperCase();
            lines.add(
              _BreakdownRow(
                label: method,
                value:
                    '${widget.currency} '
                    '${NumberFormat('#,##0.00').format(record.amount ?? 0)}',
              ),
            );
            final payer = record.payerName?.trim();
            if (payer != null && payer.isNotEmpty) {
              lines.add(
                _PayerLine(
                  payerName: payer,
                  differsFromCustomer: _payerDiffersFromCustomer(payer),
                ),
              );
            }
          }
        }

        final spaced = <Widget>[];
        for (var i = 0; i < lines.length; i++) {
          if (i > 0) spaced.add(const SizedBox(height: 10));
          spaced.add(lines[i]);
        }

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _PreviewColors.surface2,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _PreviewColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: spaced,
          ),
        );
      },
    );
  }
}

/// Sub-line under a tender showing who the money actually came from.
class _PayerLine extends StatelessWidget {
  const _PayerLine({
    required this.payerName,
    required this.differsFromCustomer,
  });

  final String payerName;
  final bool differsFromCustomer;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.person_outline_rounded,
            size: 15,
            color: differsFromCustomer
                ? _PreviewColors.pendingInk
                : _PreviewColors.ink3,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '${context.flipperL10n.paidBy} ',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: _PreviewColors.ink3,
                    ),
                  ),
                  TextSpan(
                    text: payerName,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _PreviewColors.ink1,
                    ),
                  ),
                  if (differsFromCustomer)
                    TextSpan(
                      text: '  · ${context.flipperL10n.refundPayerDiffers}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _PreviewColors.pendingInk,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FinancialBreakdown extends StatelessWidget {
  const _FinancialBreakdown({
    required this.currency,
    required this.taxAmount,
    required this.refundAmount,
  });

  final String currency;
  final String taxAmount;
  final String refundAmount;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _PreviewColors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _PreviewColors.line),
      ),
      child: Column(
        children: [
          _BreakdownRow(
            label: context.flipperL10n.refundTaxIncluded,
            value: '$currency $taxAmount',
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: _DashedDivider(),
          ),
          _BreakdownRow(
            label: context.flipperL10n.refundAmountLabel,
            value: '$currency $refundAmount',
            emphasize: true,
          ),
        ],
      ),
    );
  }
}

class _BreakdownRow extends StatelessWidget {
  const _BreakdownRow({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: emphasize ? 15 : 13.5,
            fontWeight: emphasize ? FontWeight.w700 : FontWeight.w500,
            color: emphasize ? _PreviewColors.ink1 : _PreviewColors.ink2,
          ),
        ),
        const Spacer(),
        Text(
          value,
          style: _figures(
            fontSize: emphasize ? 16 : 14,
            fontWeight: FontWeight.w700,
            color: emphasize ? _PreviewColors.loss : _PreviewColors.ink1,
          ),
        ),
      ],
    );
  }
}

class _DashedDivider extends StatelessWidget {
  const _DashedDivider();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const dashWidth = 5.0;
        const dashSpace = 4.0;
        final dashCount = (constraints.maxWidth / (dashWidth + dashSpace))
            .floor();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(dashCount, (_) {
            return Container(
              width: dashWidth,
              height: 1,
              color: _PreviewColors.line,
            );
          }),
        );
      },
    );
  }
}

class _RefundActionButton extends StatelessWidget {
  const _RefundActionButton({
    required this.label,
    required this.busy,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool busy;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = enabled && !busy;
    return Material(
      color: Colors.transparent,
      child: Container(
        height: 54,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          gradient: active
              ? const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFEF5350), Color(0xFFD93A3F)],
                )
              : null,
          color: active ? null : _PreviewColors.ink4.withValues(alpha: 0.35),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: const Color(0xFFD93A3F).withValues(alpha: 0.45),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                    spreadRadius: -8,
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: active ? onTap : null,
            borderRadius: BorderRadius.circular(15),
            child: Center(
              child: busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TransactionDetailSvgs.icon(
                          TransactionDetailSvgs.refresh(),
                          size: 18,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 9),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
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
}

/// Secondary action: blue tint with a blue border (never a second hue).
class _ExchangeButton extends StatelessWidget {
  const _ExchangeButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _PreviewColors.blueTint,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: const BorderSide(color: _PreviewColors.blue, width: 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: onTap,
        child: SizedBox(
          height: 52,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TransactionDetailSvgs.icon(
                TransactionDetailSvgs.swap(),
                size: 18,
                color: _PreviewColors.blue,
              ),
              const SizedBox(width: 9),
              Text(
                context.flipperL10n.exchangeItemButton,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: _PreviewColors.blue,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PrintCopyButton extends StatelessWidget {
  const _PrintCopyButton({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _PreviewColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: const BorderSide(color: _PreviewColors.line, width: 1.5),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(15),
        onTap: busy ? null : onTap,
        child: SizedBox(
          height: 52,
          child: Center(
            child: busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TransactionDetailSvgs.icon(
                        TransactionDetailSvgs.print(),
                        size: 18,
                        color: _PreviewColors.ink2,
                      ),
                      const SizedBox(width: 9),
                      Text(
                        context.flipperL10n.refundPrintCopy,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: _PreviewColors.ink2,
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

_PreviewStatus _statusFor(FlipperAppLocalizations l10n, ITransaction? tx) {
  if (tx == null) {
    return _PreviewStatus(
      label: l10n.checkoutStatusCompleted.toUpperCase(),
      background: _PreviewColors.gainTint,
      foreground: _PreviewColors.gainInk,
      dot: _PreviewColors.gain,
    );
  }

  if (isTransactionRefunded(tx)) {
    final normalized = (tx.status ?? '').toLowerCase();
    if (normalized == 'partially_refunded') {
      return _PreviewStatus(
        label: l10n.refundStatusPartiallyRefunded.toUpperCase(),
        background: _PreviewColors.pendingTint,
        foreground: _PreviewColors.pendingInk,
        dot: _PreviewColors.pendingDot,
      );
    }
    return _PreviewStatus(
      label: l10n.refunded.toUpperCase(),
      background: _PreviewColors.lossTint,
      foreground: _PreviewColors.lossInk,
      dot: _PreviewColors.loss,
    );
  }

  final normalized = (tx.status ?? 'unknown').toLowerCase();
  switch (normalized) {
    case 'pending':
    case 'waiting':
    case 'waitingmomocomplete':
      return _PreviewStatus(
        label: l10n.orderStatusPending.toUpperCase(),
        background: _PreviewColors.pendingTint,
        foreground: _PreviewColors.pendingInk,
        dot: _PreviewColors.pendingDot,
      );
    case 'completed':
    case 'complete':
      return _PreviewStatus(
        label: l10n.checkoutStatusCompleted.toUpperCase(),
        background: _PreviewColors.gainTint,
        foreground: _PreviewColors.gainInk,
        dot: _PreviewColors.gain,
      );
    case 'parked':
      return _PreviewStatus(
        label: l10n.refundStatusParked.toUpperCase(),
        background: _PreviewColors.blueTint,
        foreground: _PreviewColors.blue,
        dot: _PreviewColors.blue,
      );
    default:
      return _PreviewStatus(
        label: (tx.status ?? l10n.dashUnknown).toUpperCase(),
        background: _PreviewColors.surface2,
        foreground: _PreviewColors.ink2,
        dot: _PreviewColors.ink3,
      );
  }
}

String _subtitleFor(FlipperAppLocalizations l10n, ITransaction? tx) {
  final payment = _paymentLabel(l10n, tx?.paymentType).toUpperCase();
  final instant = tx?.lastTouched ?? tx?.updatedAt ?? tx?.createdAt;
  final datePart = instant != null
      ? DateFormat('MMM dd, yyyy').format(instant).toUpperCase()
      : '—';
  return '${l10n.refundSaleSubtitle(payment).toUpperCase()} · $datePart';
}

String _paymentLabel(FlipperAppLocalizations l10n, String? paymentType) {
  if (paymentType == null || paymentType.trim().isEmpty) return l10n.cash;
  final upper = paymentType.toUpperCase();
  final method = canonicalPaymentMethod(upper);
  if (method == kAirtelMoney) return 'Airtel Money';
  if (method == kMobileMoney) return 'MoMo';
  if (upper.contains('CARD')) return l10n.refundPaymentCard;
  if (upper.contains('CASH')) return l10n.cash;
  return paymentType;
}

String _shortTransactionId(String id) {
  if (id.length <= 20) return id;
  return '${id.substring(0, 13)}...';
}
