import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, FlipperMessenger;
import 'dart:async';

import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/incoming_orders/request_stock/request_stock_draft.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/ordering/ordering_state.dart';
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_card.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_section_label.dart';
import 'package:flipper_dashboard/widgets/mpos/mpos_states.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/states/productListProvider.dart'
    show productFromSupplier;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Route name of the flow's first page, so a sent request can close the
/// whole flow in one step.
const kRequestStockRoute = 'request-stock';

/// The phone's Request stock flow: pick a branch, add what you need from its
/// catalogue, review and send. True once a request was sent.
Future<bool> openRequestStock(BuildContext context) async {
  HapticFeedback.selectionClick();
  final sent = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      settings: const RouteSettings(name: kRequestStockRoute),
      builder: (_) => const RequestStockBranchPage(),
    ),
  );
  return sent == true;
}

String _initials(String name) {
  final words = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '·';
  final first = words.first.characters.first;
  final second = words.length > 1 ? words[1].characters.first : '';
  return (first + second).toUpperCase();
}

/// Step 1: which branch to ask.
class RequestStockBranchPage extends ConsumerStatefulWidget {
  const RequestStockBranchPage({super.key});

  @override
  ConsumerState<RequestStockBranchPage> createState() =>
      _RequestStockBranchPageState();
}

class _RequestStockBranchPageState
    extends ConsumerState<RequestStockBranchPage> {
  final _search = TextEditingController();
  String _needle = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _pick(Branch branch) {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RequestStockItemsPage(supplier: branch),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final options = ref.watch(orderingSupplierOptionsProvider);

    bool matches(Branch b) =>
        _needle.isEmpty || (b.name ?? '').toLowerCase().contains(_needle);

    final children = <Widget>[];
    if (options.hasError && !options.hasValue) {
      children.add(
        MposErrorState(
          title: l10n.orderingCouldNotLoadSuppliers,
          onRetry: () => ref.invalidate(orderingSupplierOptionsProvider),
        ),
      );
    } else if (!options.hasValue) {
      children.add(const MposSkeletonList(rows: 4, rowHeight: 72));
    } else {
      final data = options.requireValue;
      final frequent = data.frequent.where(matches).toList();
      final others = data.others.where(matches).toList();
      void section(String label, List<Branch> list) {
        if (list.isEmpty) return;
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
            child: MposSectionLabel(label),
          ),
        );
        for (final b in list) {
          children
            ..add(_BranchRow(branch: b, onTap: () => _pick(b)))
            ..add(const SizedBox(height: 10));
        }
      }

      section(l10n.orderingFrequentSuppliers, frequent);
      section(
        frequent.isEmpty
            ? l10n.orderingBranchesYouCanOrderFrom
            : l10n.orderingOtherBranchesYouCanOrderFrom,
        others,
      );
      if (children.isEmpty) {
        children.add(
          _Calm(
            icon: Icons.storefront_outlined,
            title: _needle.isEmpty
                ? l10n.orderingNoOtherBranch
                : l10n.orderingNoSupplierMatches(_search.text.trim()),
            hint: _needle.isEmpty ? l10n.orderingNoOtherBranchHint : null,
          ),
        );
      }
    }

    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: HandoverTopBar(
        title: l10n.requestStockFromTitle,
        subtitle: l10n.requestStockStep(1),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: _SearchField(
              controller: _search,
              hint: l10n.orderingSearchSuppliersHint,
              onChanged: (v) =>
                  setState(() => _needle = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

class _BranchRow extends StatelessWidget {
  const _BranchRow({required this.branch, required this.onTap});

  final Branch branch;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final name = branch.name ?? '—';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(MposTokens.radiusLg),
        onTap: onTap,
        child: MposCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              PersonAvatar(initials: _initials(name), size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: PosTokens.ink1,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: PosTokens.ink4),
            ],
          ),
        ),
      ),
    );
  }
}

/// Step 2: what to ask for, from [supplier]'s catalogue.
class RequestStockItemsPage extends ConsumerStatefulWidget {
  const RequestStockItemsPage({super.key, required this.supplier});

  final Branch supplier;

  @override
  ConsumerState<RequestStockItemsPage> createState() =>
      _RequestStockItemsPageState();
}

class _RequestStockItemsPageState extends ConsumerState<RequestStockItemsPage> {
  final _draft = RequestStockDraft();
  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    // The draft is not disposed: the review page above may still be
    // detaching from it while both routes close after a send.
    super.dispose();
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted) setState(() => _query = value.trim());
    });
  }

  Future<void> _confirmLeave() async {
    final l10n = context.flipperL10n;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.requestStockDiscard),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.requestStockKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            style: TextButton.styleFrom(foregroundColor: PosTokens.lossInk),
            child: Text(l10n.requestStockDiscardYes),
          ),
        ],
      ),
    );
    // `pop` (unlike the back button's `maybePop`) does not ask PopScope.
    if (discard == true && mounted) Navigator.of(context).pop();
  }

  void _review() {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            RequestStockReviewPage(supplier: widget.supplier, draft: _draft),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final name = widget.supplier.name ?? '—';
    final catalogue = ref.watch(
      productFromSupplier((
        supplierId: widget.supplier.id,
        searchString: _query,
      )),
    );

    Widget list;
    final variants = catalogue.value;
    if (variants == null) {
      list = catalogue.hasError
          ? MposErrorState(
              onRetry: () => ref.invalidate(
                productFromSupplier((
                  supplierId: widget.supplier.id,
                  searchString: _query,
                )),
              ),
            )
          : const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: MposSkeletonList(rows: 6, rowHeight: 76),
            );
    } else if (variants.isEmpty) {
      list = ListView(
        children: [
          _Calm(
            icon: Icons.search_off_rounded,
            title: l10n.requestStockNoProducts,
          ),
        ],
      );
    } else {
      list = ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: variants.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, i) => _ProductRow(
          key: ValueKey(variants[i].id),
          variant: variants[i],
          draft: _draft,
        ),
      );
    }

    return ListenableBuilder(
      listenable: _draft,
      builder: (context, _) => PopScope(
        canPop: _draft.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _confirmLeave();
        },
        child: Scaffold(
          backgroundColor: MposTokens.bg,
          appBar: HandoverTopBar(
            title: l10n.receiveFrom(name),
            subtitle: l10n.requestStockStep(2),
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: _SearchField(
                  controller: _search,
                  hint: l10n.searchProducts,
                  onChanged: _onSearch,
                ),
              ),
              Expanded(child: list),
              HandoverFooter(
                children: [
                  if (!_draft.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        l10n.deliveryItemsSummary(
                          _draft.lineCount,
                          _draft.unitCount,
                        ),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: PosTokens.ink2,
                          fontFeatures: kTabular,
                        ),
                      ),
                    ),
                  HandoverPrimaryButton(
                    label: l10n.requestStockReview,
                    onPressed: _draft.isEmpty ? null : _review,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A catalogue product: the supplier's stock on hand, and Add or a stepper.
class _ProductRow extends StatelessWidget {
  const _ProductRow({super.key, required this.variant, required this.draft});

  final Variant variant;
  final RequestStockDraft draft;

  // Each row follows the draft itself: the list around it is built once per
  // catalogue load, not on every tap.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) => _row(context),
  );

  Widget _row(BuildContext context) {
    final l10n = context.flipperL10n;
    final qty = draft.qtyOf(variant.id);
    final onHand = variant.stock?.currentStock;
    final none = onHand != null && onHand <= 0;
    final stock = onHand == null
        ? null
        : none
        ? l10n.requestStockNoneInStock
        : l10n.inStockCount(_qty(onHand));

    return MposCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  variant.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: PosTokens.ink1,
                  ),
                ),
                if (stock != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    stock,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: none ? FontWeight.w600 : FontWeight.w400,
                      color: none ? MposTokens.warnAmber : PosTokens.ink3,
                      fontFeatures: kTabular,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (qty == 0)
            _AddButton(
              label: l10n.requestStockAdd,
              semanticLabel: l10n.receiveMore(variant.name),
              onTap: () {
                HapticFeedback.selectionClick();
                draft.set(variant, 1);
              },
            )
          else
            QtyStepper(
              name: variant.name,
              value: qty,
              onChanged: (v) => draft.set(variant, v),
            ),
        ],
      ),
    );
  }
}

String _qty(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

class _AddButton extends StatelessWidget {
  const _AddButton({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: Material(
        color: PosTokens.blueTint,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.add_rounded, size: 18, color: PosTokens.blue),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: PosTokens.blue,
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

/// − count +, with the count tappable to type a number.
class QtyStepper extends StatelessWidget {
  const QtyStepper({
    super.key,
    required this.name,
    required this.value,
    required this.onChanged,
  });

  final String name;
  final int value;
  final ValueChanged<int> onChanged;

  Future<void> _type(BuildContext context) async {
    final typed = await showRequestQuantitySheet(
      context,
      name: name,
      initial: value,
    );
    if (typed != null) onChanged(typed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _StepButton(
          icon: Icons.remove_rounded,
          semanticLabel: l10n.receiveLess(name),
          onTap: () {
            HapticFeedback.selectionClick();
            onChanged(value - 1);
          },
        ),
        GestureDetector(
          onTap: () => _type(context),
          child: SizedBox(
            width: 48,
            child: Text(
              '$value',
              key: ValueKey('qty-$name'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: PosTokens.ink1,
                fontFeatures: kTabular,
              ),
            ),
          ),
        ),
        _StepButton(
          icon: Icons.add_rounded,
          semanticLabel: l10n.receiveMore(name),
          onTap: () {
            HapticFeedback.selectionClick();
            onChanged(value + 1);
          },
        ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.onTap,
    required this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 40,
          height: 40,
          margin: const EdgeInsets.all(2),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: PosTokens.blueTint,
          ),
          child: Icon(icon, size: 20, color: PosTokens.blue),
        ),
      ),
    );
  }
}

/// Type a quantity for [name]. Null when dismissed.
Future<int?> showRequestQuantitySheet(
  BuildContext context, {
  required String name,
  required int initial,
}) {
  final l10n = context.flipperL10n;
  final controller = TextEditingController(text: '$initial')
    ..selection = TextSelection(baseOffset: 0, extentOffset: '$initial'.length);
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    backgroundColor: PosTokens.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheet) {
      void submit() {
        final v = int.tryParse(controller.text.trim());
        Navigator.of(sheet).pop(
          v == null || v < 0 ? null : (v > kMaxRequestQty ? kMaxRequestQty : v),
        );
      }

      return Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(sheet).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: PosTokens.ink1,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter('$kMaxRequestQty'.length),
              ],
              textAlign: TextAlign.center,
              onSubmitted: (_) => submit(),
              style: const TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                fontFeatures: kTabular,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: PosTokens.surface2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 16),
            HandoverPrimaryButton(label: l10n.done, onPressed: submit),
          ],
        ),
      );
    },
  ).whenComplete(controller.dispose);
}

/// Step 3: check the request, add a note, send it.
class RequestStockReviewPage extends ConsumerStatefulWidget {
  const RequestStockReviewPage({
    super.key,
    required this.supplier,
    required this.draft,
  });

  final Branch supplier;
  final RequestStockDraft draft;

  @override
  ConsumerState<RequestStockReviewPage> createState() =>
      _RequestStockReviewPageState();
}

class _RequestStockReviewPageState
    extends ConsumerState<RequestStockReviewPage> {
  final _note = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    widget.draft.addListener(_onDraft);
  }

  @override
  void dispose() {
    widget.draft.removeListener(_onDraft);
    _note.dispose();
    super.dispose();
  }

  /// Everything taken off: nothing left to review.
  void _onDraft() {
    if (widget.draft.isEmpty && mounted) Navigator.of(context).maybePop();
  }

  Future<void> _send() async {
    // A second tap in the same frame, before the button shows busy.
    if (_sending) return;
    final l10n = context.flipperL10n;
    final services = ref.read(branchServicesProvider);
    final requester = services.box.getBranchId();
    if (requester == null) {
      talker.error('Request stock: no active branch on this device');
      _showFailed(l10n.requestStockFailed);
      return;
    }
    setState(() => _sending = true);
    try {
      await widget.draft.send(
        store: services.strategy,
        supplierBranchId: widget.supplier.id,
        supplierBranchName: widget.supplier.name,
        requesterBranchId: requester,
        note: _note.text,
      );
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      final lines = widget.draft.lineCount;
      final units = widget.draft.unitCount;
      final nav = Navigator.of(context);
      // Close the whole flow: the branch page is replaced by the receipt and
      // reports "sent" to whoever opened it.
      nav.popUntil((r) => r.settings.name == kRequestStockRoute || r.isFirst);
      nav.pushReplacement(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => RequestStockSentPage(
            supplierName: widget.supplier.name ?? '—',
            lines: lines,
            units: units,
          ),
        ),
        result: true,
      );
    } catch (e, s) {
      talker.error('Request stock failed: $e', e, s);
      if (!mounted) return;
      setState(() => _sending = false);
      _showFailed(l10n.requestStockFailed);
    }
  }

  void _showFailed(String message) {
    ScaffoldMessenger.of(
      context,
    ).showFlipperMessage(message, tone: FlipperMessageTone.error);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final name = widget.supplier.name ?? '—';
    return ListenableBuilder(
      listenable: widget.draft,
      builder: (context, _) {
        final draft = widget.draft;
        return Scaffold(
          backgroundColor: MposTokens.bg,
          appBar: HandoverTopBar(
            title: l10n.requestStockReview,
            subtitle: '${l10n.receiveFrom(name)} · ${l10n.requestStockStep(3)}',
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  children: [
                    for (final line in draft.lines) ...[
                      MposCard(
                        padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                line.variant.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: PosTokens.ink1,
                                ),
                              ),
                            ),
                            QtyStepper(
                              name: line.variant.name,
                              value: line.qty,
                              onChanged: (v) => draft.set(line.variant, v),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 6),
                    TextField(
                      controller: _note,
                      minLines: 2,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: l10n.requestStockNoteHint(name),
                        filled: true,
                        fillColor: PosTokens.surface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: const BorderSide(color: PosTokens.line),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: const BorderSide(color: PosTokens.line),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              HandoverFooter(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      l10n.deliveryItemsSummary(
                        draft.lineCount,
                        draft.unitCount,
                      ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: PosTokens.ink2,
                        fontFeatures: kTabular,
                      ),
                    ),
                  ),
                  HandoverPrimaryButton(
                    label: l10n.requestStockSend,
                    icon: Icons.send_rounded,
                    busy: _sending,
                    onPressed: draft.isEmpty ? null : _send,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The request went out: what was asked of whom, and where to find it.
class RequestStockSentPage extends StatelessWidget {
  const RequestStockSentPage({
    super.key,
    required this.supplierName,
    required this.lines,
    required this.units,
  });

  final String supplierName;
  final int lines;
  final int units;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Scaffold(
      backgroundColor: MposTokens.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Spacer(flex: 2),
            const Center(child: HandoverCheckBadge()),
            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Text(
                l10n.requestStockSent(supplierName),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: PosTokens.ink1,
                  letterSpacing: -0.3,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.deliveryItemsSummary(lines, units),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: PosTokens.ink2,
                fontFeatures: kTabular,
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                l10n.requestStockSentHint(supplierName),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  color: PosTokens.ink3,
                ),
              ),
            ),
            const Spacer(flex: 3),
            HandoverFooter(
              children: [
                HandoverPrimaryButton(
                  label: l10n.done,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search_rounded, color: PosTokens.ink3),
        filled: true,
        fillColor: PosTokens.surface,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: PosTokens.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: PosTokens.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: PosTokens.blue, width: 1.5),
        ),
      ),
    );
  }
}

class _Calm extends StatelessWidget {
  const _Calm({required this.icon, required this.title, this.hint});

  final IconData icon;
  final String title;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 56, 24, 0),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
              color: PosTokens.blueTint,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 34, color: PosTokens.blue),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: PosTokens.ink1,
            ),
          ),
          if (hint != null) ...[
            const SizedBox(height: 6),
            Text(
              hint!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: PosTokens.ink3),
            ),
          ],
        ],
      ),
    );
  }
}
