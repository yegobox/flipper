import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_derive.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_balance_service.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/accounting_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

/// The bank's own balance (from its SMS) against the Books ledger.
///
/// SMS lines nobody has matched yet are money the bank already counts and
/// Books does not, so they explain that much of the gap; whatever is left is
/// the unexplained difference an adjustment can close.
///
/// Only lines the balance observed at [asOf] can include are counted. A bank
/// line carries a date but no time, so a line dated before [asOf]'s day is
/// known to be earlier; a line on the same day may have come after the
/// balance SMS, so it is left out rather than guessed (as is a line with no
/// date). Later lines are left out too.
class SmsBalanceCheck {
  SmsBalanceCheck({
    required this.bank,
    required this.books,
    required List<BankLine> lines,
    required DateTime asOf,
  }) : pendingLines = lines
           .where((l) => l.isFromSms && !l.matched && _before(l, asOf))
           .toList();

  static bool _before(BankLine line, DateTime asOf) {
    final day = DateTime.tryParse(line.isoDate ?? '');
    final local = asOf.toLocal();
    return day != null &&
        day.isBefore(DateTime(local.year, local.month, local.day));
  }

  final int bank;
  final int books;
  final List<BankLine> pendingLines;

  int get pendingNet => pendingLines.fold(0, (s, l) => s + l.amt);
  int get difference => bank - books;
  int get unexplained => difference - pendingNet;
}

String smsBalanceTime(DateTime at) => DateFormat('d MMM, HH:mm').format(at);

class SmsBalanceCheckCard extends StatefulWidget {
  const SmsBalanceCheckCard({
    super.key,
    required this.total,
    required this.accounts,
    required this.check,
    required this.onPostAdjustment,
    this.onSaveAlert,
    this.alert,
    this.gaps = const [],
  });

  final SmsBalanceTotal total;
  final List<SmsAccountBalance> accounts;
  final SmsBalanceCheck check;
  final SmsBalanceAlert? alert;

  /// Where SMS seem to be missing on this account, newest last.
  final List<SmsBalanceGap> gaps;

  /// Posts an entry moving Books by the unexplained difference.
  final void Function(int amount) onPostAdjustment;

  /// Saves the low-balance alert level; completes when it is stored. Null
  /// hides the field: alerts are kept for Bank and Mobile Money as a whole,
  /// not for one bank's own account.
  final Future<void> Function(int threshold)? onSaveAlert;

  @override
  State<SmsBalanceCheckCard> createState() => _SmsBalanceCheckCardState();
}

class _SmsBalanceCheckCardState extends State<SmsBalanceCheckCard> {
  late final TextEditingController _threshold = TextEditingController(
    text: widget.alert == null ? '' : '${widget.alert!.threshold}',
  );
  bool _saving = false;

  @override
  void dispose() {
    _threshold.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = int.tryParse(_threshold.text.trim());
    if (value == null) return;
    setState(() => _saving = true);
    try {
      await widget.onSaveAlert?.call(value);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static const _chipColors = [
    Color(0xFF0E7490),
    AccountingTokens.accent,
    AccountingTokens.violet,
    Color(0xFF0F766E),
    AccountingTokens.warnAmber,
  ];

  /// A tile of the Bank − Books = Difference strip.
  Widget _tile({
    Key? key,
    required String label,
    required int amount,
    String? note,
    Color? fill,
    Color? valueColor,
  }) {
    return Expanded(
      child: Container(
        key: key,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: fill ?? AccountingTokens.surface2,
          borderRadius: BorderRadius.circular(AccountingTokens.radiusMd),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(), style: AccountingTokens.tableHead),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                money(amount),
                style: AccountingTokens.mono(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: valueColor ?? AccountingTokens.ink1,
                ),
              ),
            ),
            if (note != null) ...[
              const SizedBox(height: 3),
              Text(
                note,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AccountingTokens.sans(
                  fontSize: 12,
                  color: AccountingTokens.ink3,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _operator(String symbol) => SizedBox(
    width: 28,
    child: Center(
      child: Text(
        symbol,
        style: AccountingTokens.sans(
          fontSize: 20,
          color: AccountingTokens.ink4,
        ),
      ),
    ),
  );

  /// A bordered group of rows separated by hairlines.
  Widget _panel(List<Widget> rows, {Color? fill, Color? border}) {
    final line = border ?? AccountingTokens.line;
    return Container(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AccountingTokens.radiusMd),
        border: Border.all(color: line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: line),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _accountRow(SmsAccountBalance a) {
    final words = a.label.split(RegExp(r'[^A-Za-z0-9]+'))
      ..removeWhere((w) => w.isEmpty);
    final initials = words.isEmpty
        ? '?'
        : words.first.substring(0, words.first.length.clamp(1, 3));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color:
                  _chipColors[words.isEmpty
                      ? 0
                      : words.first.hashCode.abs() % _chipColors.length],
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              initials.toUpperCase(),
              style: AccountingTokens.sans(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              a.label,
              overflow: TextOverflow.ellipsis,
              style: AccountingTokens.sans(
                fontSize: 13.5,
                color: AccountingTokens.ink2,
              ),
            ),
          ),
          Text(
            smsBalanceTime(a.observedAt),
            style: AccountingTokens.sans(
              fontSize: 12.5,
              color: AccountingTokens.ink3,
            ),
          ),
          SizedBox(
            width: 110,
            child: Text(
              money(a.balance),
              textAlign: TextAlign.right,
              style: AccountingTokens.mono(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bridgeRow(
    Widget label,
    int amount, {
    Key? key,
    bool strong = false,
    Color? fill,
    Color? color,
  }) {
    return Container(
      key: key,
      color: fill,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(child: label),
          Text(
            money(amount),
            style: AccountingTokens.mono(
              fontSize: 13.5,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
              color:
                  color ??
                  (amount < 0
                      ? AccountingTokens.lossInk
                      : AccountingTokens.ink1),
            ),
          ),
        ],
      ),
    );
  }

  Widget _callout({
    required IconData icon,
    required Color iconColor,
    required Color fill,
    required Color border,
    required String title,
    String? hint,
    Widget? action,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AccountingTokens.radiusMd),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AccountingTokens.surface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: iconColor),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AccountingTokens.sans(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (hint != null)
                  Text(
                    hint,
                    style: AccountingTokens.sans(
                      fontSize: 12.5,
                      color: AccountingTokens.ink2,
                    ),
                  ),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: 12), action],
        ],
      ),
    );
  }

  Widget _warnLine(Widget lead, Widget text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
    child: Row(
      children: [
        lead,
        const SizedBox(width: 12),
        Expanded(child: text),
      ],
    ),
  );

  Widget _gapArrow(bool incoming) => Container(
    width: 24,
    height: 24,
    decoration: BoxDecoration(
      color: incoming ? AccountingTokens.gainTint : AccountingTokens.lossTint,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(
      incoming ? Icons.south_rounded : Icons.north_rounded,
      size: 14,
      color: incoming ? AccountingTokens.gainInk : AccountingTokens.lossInk,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final check = widget.check;
    final agrees = check.unexplained == 0;
    final warn = AccountingTokens.sans(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: AccountingTokens.lossInk,
    );
    final gapText = AccountingTokens.sans(
      fontSize: 13,
      color: AccountingTokens.ink2,
    );
    final resultColor = agrees
        ? AccountingTokens.gainInk
        : AccountingTokens.lossInk;
    final timeLabel = smsBalanceTime(widget.total.observedAt);
    final hasWarnings = widget.gaps.isNotEmpty || widget.total.stale;
    return AccountingCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AccountingCardHeader(
            title: l10n.booksSmsBalanceCheck,
            subtitle: l10n.booksSmsBalanceSubtitle(timeLabel),
            trailing: Container(
              key: const Key('sms-balance-status'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: agrees
                    ? AccountingTokens.gainTint
                    : AccountingTokens.lossTint,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: resultColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    agrees
                        ? l10n.booksSmsBalanceBalanced
                        : l10n.booksSmsBalanceOutBy(money(check.unexplained)),
                    style: AccountingTokens.sans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: resultColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _tile(
                        label: l10n.booksSmsBalanceBank,
                        amount: check.bank,
                        note: timeLabel,
                      ),
                      _operator('−'),
                      _tile(
                        label: l10n.booksSmsBalanceBooks,
                        amount: check.books,
                        note: widget.total.bankAccountCode,
                      ),
                      _operator('='),
                      _tile(
                        key: const Key('sms-balance-difference'),
                        label: l10n.booksSmsBalanceDifference,
                        amount: check.difference,
                        fill: agrees
                            ? AccountingTokens.gainTint
                            : AccountingTokens.lossTint,
                        valueColor: resultColor,
                      ),
                    ],
                  ),
                ),
                if (widget.accounts.length > 1) ...[
                  const SizedBox(height: 16),
                  _panel([
                    Container(
                      color: const Color(0xFFFAFBFE),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 9,
                      ),
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.booksSmsBalanceAccountsHeading.toUpperCase(),
                        style: AccountingTokens.tableHead,
                      ),
                    ),
                    for (var i = 0; i < widget.accounts.length; i++)
                      _accountRow(widget.accounts[i]),
                  ]),
                ],
                const SizedBox(height: 16),
                _panel([
                  _bridgeRow(
                    Text(
                      l10n.booksSmsBalanceDifference,
                      style: AccountingTokens.sans(
                        fontSize: 13.5,
                        color: AccountingTokens.ink2,
                      ),
                    ),
                    check.difference,
                  ),
                  if (check.pendingLines.isNotEmpty)
                    _bridgeRow(
                      Text(
                        l10n.booksSmsBalancePending(check.pendingLines.length),
                        style: AccountingTokens.sans(
                          fontSize: 13.5,
                          color: AccountingTokens.ink2,
                        ),
                      ),
                      check.pendingNet,
                    ),
                  _bridgeRow(
                    Text(
                      l10n.booksSmsBalanceUnexplained,
                      style: AccountingTokens.sans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    check.unexplained,
                    key: const Key('sms-balance-unexplained'),
                    strong: true,
                    fill: const Color(0xFFFAFBFE),
                    color: agrees ? AccountingTokens.gainInk : null,
                  ),
                ]),
                const SizedBox(height: 16),
                if (agrees)
                  _callout(
                    icon: Icons.check_circle_outline,
                    iconColor: AccountingTokens.gainInk,
                    fill: AccountingTokens.gainTint,
                    border: const Color(0xFFBFE6CF),
                    title: l10n.booksSmsBalanceAgrees,
                  )
                else
                  _callout(
                    icon: Icons.warning_amber_rounded,
                    iconColor: AccountingTokens.warnAmber,
                    fill: AccountingTokens.warnTint,
                    border: const Color(0xFFF8DDB4),
                    title: l10n.booksSmsBalanceAdjustTitle,
                    hint: l10n.booksSmsBalanceAdjustHint(
                      money(check.unexplained),
                    ),
                    action: AccountingButton(
                      key: const Key('sms-balance-adjust'),
                      label: l10n.booksSmsBalancePostAdjustment,
                      small: true,
                      onPressed: () =>
                          widget.onPostAdjustment(check.unexplained),
                    ),
                  ),
                if (hasWarnings) ...[
                  const SizedBox(height: 16),
                  _panel(
                    fill: const Color(0xFFFFF7F6),
                    border: const Color(0xFFF4CFCB),
                    [
                      for (final g in widget.gaps.reversed.take(3))
                        _warnLine(
                          _gapArrow(g.amount >= 0),
                          Text(
                            (g.amount < 0
                                ? l10n.booksSmsBalanceGapOut
                                : l10n.booksSmsBalanceGapIn)(
                              money(g.amount.abs()),
                              smsBalanceTime(g.after),
                              smsBalanceTime(g.before),
                            ),
                            style: gapText,
                          ),
                        ),
                      if (widget.gaps.isNotEmpty)
                        _warnLine(
                          const Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                            color: AccountingTokens.lossInk,
                          ),
                          Text(
                            l10n.booksSmsBalanceGapHint,
                            key: const Key('sms-balance-gap-hint'),
                            style: warn,
                          ),
                        ),
                      if (widget.total.stale)
                        _warnLine(
                          const Icon(
                            Icons.schedule_rounded,
                            size: 18,
                            color: AccountingTokens.lossInk,
                          ),
                          Text(
                            l10n.booksSmsBalanceStale,
                            key: const Key('sms-balance-stale'),
                            style: warn,
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (widget.onSaveAlert != null) ...[
            Divider(height: 1, thickness: 1, color: AccountingTokens.line),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: const BoxDecoration(
                color: Color(0xFFFAFBFE),
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(AccountingTokens.radiusLg),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: AccountingTokens.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AccountingTokens.line),
                    ),
                    child: const Icon(
                      Icons.notifications_none_rounded,
                      size: 18,
                      color: AccountingTokens.ink3,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.booksSmsBalanceAlertTitle,
                          style: AccountingTokens.sans(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          l10n.booksSmsBalanceAlertLabel,
                          style: AccountingTokens.sans(
                            fontSize: 12,
                            color: AccountingTokens.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 170,
                    child: TextField(
                      key: const Key('sms-balance-alert-field'),
                      controller: _threshold,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.right,
                      style: AccountingTokens.mono(fontSize: 13),
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: AccountingTokens.surface,
                        prefixText: 'RWF  ',
                        prefixStyle: AccountingTokens.sans(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AccountingTokens.ink3,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AccountingTokens.lineStrong,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AccountingTokens.lineStrong,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AccountingTokens.accent,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AccountingButton(
                    key: const Key('sms-balance-alert-save'),
                    label: l10n.save,
                    small: true,
                    primary: true,
                    isLoading: _saving,
                    onPressed: _saving ? null : _save,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
