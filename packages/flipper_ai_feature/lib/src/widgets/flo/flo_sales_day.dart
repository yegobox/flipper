import 'package:flipper_design_system/flipper_design_system.dart'
    show
        captionStyle,
        Corners,
        FlipperButton,
        FlipperColors,
        FlipperMessageAction,
        FlipperMessageTone,
        FlipperMessenger,
        FontSizes,
        heading3Style,
        headlineStyle,
        Insets,
        Sizes;
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/flo_models.dart';
import '../../theme/flo_theme.dart';

/// Numbers with the separators of the app's language. intl has no
/// Kinyarwanda data, so rw falls back to English.
NumberFormat _numbers(BuildContext context, String pattern) => NumberFormat(
    pattern,
    Intl.verifiedLocale(
        context.flipperL10n.localeName, NumberFormat.localeExists,
        onFailure: (_) => 'en'));

class FloSalesCard extends StatefulWidget {
  const FloSalesCard(
      {super.key,
      required this.day,
      this.currency = 'RWF',
      required this.shopName,
      required this.onDetails});
  final FloSalesDay day;
  final String shopName;
  final String currency;
  final VoidCallback onDetails;

  @override
  State<FloSalesCard> createState() => _FloSalesCardState();
}

class _FloSalesCardState extends State<FloSalesCard> {
  int? _target;
  String get _key =>
      'flo.salesTarget.${widget.day.branchId}.${widget.currency}';
  String _amount(num value) =>
      _numbers(context, widget.currency == 'RWF' ? '#,##0' : '#,##0.##')
          .format(value);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(FloSalesCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.day.branchId != widget.day.branchId ||
        oldWidget.currency != widget.currency) {
      _target = null;
      _load();
    }
  }

  // Prefs can throw on a Windows till whose prefs file is corrupt: the card
  // then works without a saved target instead of failing.
  Future<void> _load() async {
    final key = _key;
    int? target;
    try {
      target = (await SharedPreferences.getInstance()).getInt(key);
    } catch (_) {
      return;
    }
    if (mounted && key == _key) setState(() => _target = target);
  }

  Future<void> _edit() async {
    final key = _key;
    final value = await showDialog<int>(
        context: context,
        builder: (_) => _TargetDialog(_target, widget.currency));
    if (value == null || !mounted || key != _key) return;
    await _save(key, value);
  }

  /// Saves [value] (0 removes the target); a failure offers to save again.
  Future<void> _save(String key, int value) async {
    SharedPreferences? prefs;
    var saved = false;
    try {
      prefs = await SharedPreferences.getInstance();
      saved =
          value == 0 ? await prefs.remove(key) : await prefs.setInt(key, value);
    } catch (_) {}
    // shared_preferences changes its cache before the store answers: read
    // the store again so a reopened card never shows an unsaved target.
    if (!saved) await prefs?.reload().catchError((_) {});
    if (!mounted || key != _key) return;
    if (saved) {
      setState(() => _target = value == 0 ? null : value);
      return;
    }
    final l = context.flipperL10n;
    ScaffoldMessenger.of(context).showFlipperMessage(l.floTargetSaveFailed,
        tone: FlipperMessageTone.error,
        actions: [
          FlipperMessageAction(
              label: l.retry, onPressed: () => _save(key, value))
        ]);
  }

  Future<void> _copy() async {
    final l = context.flipperL10n;
    final d = widget.day;
    final lines = [
      '${widget.shopName} · ${DateFormat('yyyy-MM-dd').format(d.date)}',
      '${l.floStatRevenue}: ${_amount(d.revenue)} ${widget.currency}',
      '${l.floSalesCount}: ${d.sales}',
      '${l.floStatUnitsSold}: ${_numbers(context, '#,##0.###').format(d.units)}',
      if (d.sales > 0)
        '${l.floAverageSale}: ${_amount(d.average)} ${widget.currency}',
      if (_target != null)
        '${l.floDailyTarget}: ${_amount(_target!)} ${widget.currency}',
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (mounted)
      ScaffoldMessenger.of(context).showFlipperMessage(
          l.stockValueCopiedSummary,
          tone: FlipperMessageTone.success);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.flipperL10n;
    final d = widget.day;
    final target = _target;
    final remaining = target == null ? null : d.salesToReach(target);
    final muted = captionStyle.copyWith(color: FloTheme.ink2);
    final accent = remaining == 0 ? FloTheme.gainInk : FloTheme.blueDeep;
    // Container > transparent Material, not Ink: some Windows tills never
    // draw the ink layer.
    return Container(
      decoration: BoxDecoration(
        gradient: FloTheme.briefingGrad,
        borderRadius: Corners.s16Border,
        border: Border.all(color: FloTheme.line),
        boxShadow: const [FloTheme.sh1],
      ),
      child: Material(
          type: MaterialType.transparency,
          child: Padding(
              padding: EdgeInsets.fromLTRB(Insets.m + Insets.sm, Insets.sm,
                  Insets.m + Insets.sm, Insets.m),
              child: DefaultTextStyle(
                style: DefaultTextStyle.of(context)
                    .style
                    .copyWith(color: FloTheme.ink1),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Icon(Icons.insights_rounded,
                            color: FloTheme.blue, size: Sizes.iconMed),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text(l.floDaySales,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600))),
                        IconButton(
                            onPressed: _copy,
                            tooltip: l.floCopyDay,
                            icon: const Icon(Icons.copy_rounded,
                                size: 18, color: FloTheme.ink1)),
                      ]),
                      Semantics(
                          button: true,
                          label: l.floSuggestTodayTitle,
                          child: InkWell(
                            onTap: widget.onDetails,
                            child: Row(children: [
                              Expanded(
                                  child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                              '${_amount(d.revenue)} ${widget.currency}',
                                              style: headlineStyle.copyWith(
                                                  fontSize: FontSizes.s32,
                                                  letterSpacing: -0.8))))),
                              const Icon(Icons.arrow_outward_rounded,
                                  color: FloTheme.ink1, size: 20),
                            ]),
                          )),
                      SizedBox(height: Insets.sm),
                      Wrap(spacing: Insets.m, runSpacing: Insets.sm, children: [
                        Text(l.floBriefingTransactions(d.sales), style: muted),
                        if (d.sales > 0)
                          Text(
                              '${l.floAverageSale} · ${_amount(d.average)} ${widget.currency}',
                              style: muted),
                        Text(
                            '${l.floStatUnitsSold} · ${_numbers(context, '#,##0.###').format(d.units)}',
                            style: muted),
                      ]),
                      const SizedBox(height: 16),
                      const Divider(color: FloTheme.line, height: 1),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                            foregroundColor: FloTheme.blueDeep,
                            padding: EdgeInsets.zero),
                        onPressed: _edit,
                        icon: Icon(
                            target == null
                                ? Icons.add_circle_outline
                                : Icons.flag_outlined,
                            size: 18,
                            color: accent),
                        label: Text(
                            target == null
                                ? l.floSetTarget
                                : '${l.floDailyTarget} · ${_amount(target)} ${widget.currency}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      if (target != null) ...[
                        LinearProgressIndicator(
                          minHeight: 8,
                          borderRadius: Corners.s8Border,
                          color: remaining == 0 ? FloTheme.gain : FloTheme.blue,
                          backgroundColor: FloTheme.surface2,
                          value: (d.revenue / target).clamp(0, 1).toDouble(),
                          semanticsLabel: l.floDailyTarget,
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                            spacing: Insets.m,
                            runSpacing: Insets.sm,
                            children: [
                              Text(
                                  '${(100 * d.revenue / target).floor()}%  ·  ${remaining == 0 ? l.floTargetHit : "${l.floRemaining}  ${_amount(target - d.revenue)} ${widget.currency}"}',
                                  style: TextStyle(
                                      color: accent,
                                      fontWeight: FontWeight.w700)),
                              if (remaining != null && remaining > 0)
                                Text('${l.floSalesNeeded} · $remaining',
                                    style: muted),
                            ]),
                        if (target > d.revenue && d.products.isNotEmpty) ...[
                          SizedBox(height: Insets.m),
                          FlipperButton(
                            text: l.floPlanSales,
                            color: FloTheme.blue,
                            textColor: FlipperColors.onPrimary,
                            width: MediaQuery.sizeOf(context).width <
                                    FloTheme.mobileBreakpoint
                                ? double.infinity
                                : null,
                            height: Sizes.hit + Insets.sm,
                            borderRadius: Corners.s10Border,
                            textStyle: TextStyle(
                                fontSize: FontSizes.s14,
                                fontWeight: FontWeight.w600),
                            onPressed: () => showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              useSafeArea: true,
                              backgroundColor: FloTheme.surface,
                              builder: (_) => _SalesPlan(
                                  day: d,
                                  target: target,
                                  currency: widget.currency),
                            ),
                          ),
                        ],
                      ],
                    ]),
              ))),
    );
  }
}

class _TargetDialog extends StatefulWidget {
  const _TargetDialog(this.target, this.currency);
  final String currency;
  final int? target;
  @override
  State<_TargetDialog> createState() => _TargetDialogState();
}

class _TargetDialogState extends State<_TargetDialog> {
  late int? value = widget.target;
  @override
  Widget build(BuildContext context) {
    final l = context.flipperL10n;
    final valid = (value ?? 0) > 0;
    return AlertDialog(
      scrollable: true,
      title: Text(l.floDailyTarget),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(l.floTargetHint),
        const SizedBox(height: 16),
        TextFormField(
          autofocus: true,
          initialValue: value?.toString(),
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(12)
          ],
          decoration: InputDecoration(
              suffixText: widget.currency,
              border: const OutlineInputBorder(borderRadius: Corners.s8Border)),
          onChanged: (v) => setState(() => value = int.tryParse(v)),
          onFieldSubmitted: (_) {
            if ((value ?? 0) > 0) Navigator.pop(context, value);
          },
        ),
      ]),
      actions: [
        if (widget.target != null)
          TextButton(
              onPressed: () => Navigator.pop(context, 0),
              child: Text(l.remove)),
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FlipperButton(
            text: l.save,
            width: null,
            height: Sizes.hit,
            color: FloTheme.blue,
            borderRadius: Corners.s8Border,
            onPressed: valid ? () => Navigator.pop(context, value) : null),
      ],
    );
  }
}

/// Work against one snapshot. No order, message or stock write is made.
class _SalesPlan extends StatefulWidget {
  const _SalesPlan(
      {required this.day, required this.target, required this.currency});
  final FloSalesDay day;
  final int target;
  final String currency;
  @override
  State<_SalesPlan> createState() => _SalesPlanState();
}

class _SalesPlanState extends State<_SalesPlan> {
  final _qty = <String, int>{};
  String money(num n) =>
      '${_numbers(context, widget.currency == "RWF" ? "#,##0" : "#,##0.##").format(n)} ${widget.currency}';

  @override
  Widget build(BuildContext context) {
    final l = context.flipperL10n;
    final d = widget.day;
    final projected = d.products.fold<double>(
        d.revenue, (sum, p) => sum + p.price * (_qty[p.name] ?? 0));
    final gap = widget.target - projected;
    return SafeArea(
        child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .88),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 6),
                  child: Row(children: [
                    Expanded(
                        child: Text(l.floPlanSales,
                            style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.bold,
                                color: FloTheme.ink1))),
                    const CloseButton(),
                  ])),
              Container(
                  width: double.infinity,
                  margin: EdgeInsets.symmetric(horizontal: Insets.m),
                  padding: EdgeInsets.all(Insets.m),
                  decoration: BoxDecoration(
                      color: gap > 0 ? FloTheme.blueTint : FloTheme.gainTint,
                      borderRadius: Corners.s12Border),
                  child: Semantics(
                      liveRegion: true,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.floProjected,
                                style: const TextStyle(color: FloTheme.ink2)),
                            Text(money(projected),
                                style: heading3Style.copyWith(
                                    color: FloTheme.ink1)),
                            SizedBox(height: Insets.sm),
                            Text(
                                gap > 0
                                    ? '${l.floRemaining} · ${money(gap)}'
                                    : l.floTargetHit,
                                style: TextStyle(
                                    color: gap > 0
                                        ? FloTheme.blueDeep
                                        : FloTheme.gainInk,
                                    fontWeight: FontWeight.w600)),
                          ]))),
              Flexible(
                  child: ListView(
                      shrinkWrap: true,
                      padding: EdgeInsets.symmetric(
                          horizontal: Insets.l, vertical: Insets.m),
                      children: [
                    Text(l.floPlanHint,
                        style: captionStyle.copyWith(color: FloTheme.ink2)),
                    for (final p in d.products) ...[
                      const Divider(height: 24, color: FloTheme.line),
                      Text(p.name,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                      Text(money(p.price),
                          style: const TextStyle(
                              color: FloTheme.ink2, fontSize: 13)),
                      Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          children: [
                            IconButton(
                                tooltip: '${l.remove} · ${p.name}',
                                onPressed: (_qty[p.name] ?? 0) == 0
                                    ? null
                                    : () => setState(
                                        () => _qty[p.name] = _qty[p.name]! - 1),
                                icon: const Icon(Icons.remove_circle_outline)),
                            Text('${_qty[p.name] ?? 0}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
                            IconButton(
                                tooltip: '${l.add} · ${p.name}',
                                onPressed: () => setState(() =>
                                    _qty[p.name] = (_qty[p.name] ?? 0) + 1),
                                icon: const Icon(Icons.add_circle_outline,
                                    color: FloTheme.blue)),
                            if (gap > 0)
                              TextButton(
                                  style: TextButton.styleFrom(
                                      foregroundColor: FloTheme.blueDeep),
                                  onPressed: () => setState(() => _qty[p.name] =
                                      (_qty[p.name] ?? 0) +
                                          (gap / p.price).ceil()),
                                  child: Text(
                                      '${l.floFillGap} +${(gap / p.price).ceil()}')),
                          ]),
                    ],
                  ])),
            ])));
  }
}
