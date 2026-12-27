import 'dart:async';
import 'dart:io';
import 'package:flipper_dashboard/features/delegations/delegation_computer_picker.dart';
import 'package:flipper_dashboard/features/delegations/delegation_helpers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_rra_check.dart';
import 'package:flipper_dashboard/features/delegations/open_sent_receipt.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/delegation/delegation_mode.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/models/transaction_delegation.model.dart';

/// Widest the list grows on a large screen.
const double _maxContentWidth = 1080;

Future<String?> _waitForThisDeviceId({
  int maxAttempts = 10,
  Duration retryDelay = const Duration(seconds: 1),
}) async {
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final deviceId = getIt<LocalStorage>().getThisDeviceId();
    if (deviceId != null) return deviceId;
    await Future.delayed(retryDelay);
  }
  return getIt<LocalStorage>().getThisDeviceId();
}

/// The jobs as this branch's computers share them.
final delegationStoreProvider = Provider(
  (ref) => DittoDelegationJobStore(() => DittoService.instance.dittoInstance),
);

/// How far back the lists of sent receipts go.
const _sentFor = Duration(days: 7);

/// Has the lists and the menu count read the branch again, after a switch.
void refreshDelegations(WidgetRef ref) {
  ref.invalidate(delegationsProvider);
  ref.invalidate(sentDelegationsProvider);
  ref.invalidate(delegationTroubleCountProvider);
}

/// The receipts this device sent away.
final sentDelegationsProvider =
    StreamProvider.autoDispose<List<TransactionDelegation>>((ref) {
      final branchId = getIt<LocalStorage>().getBranchId();
      if (branchId == null) return Stream.value(const []);
      return ref
          .watch(delegationStoreProvider)
          .watchSent(
            branchId: branchId,
            sentFrom: ref.watch(delegationSenderProvider),
            since: DateTime.now().subtract(_sentFor),
          )
          .map(
            (jobs) => [
              for (final job in jobs) TransactionDelegation.fromJson(job.doc),
            ],
          );
    });

/// How this device signs what it sends.
final delegationSenderProvider = Provider.autoDispose<String>(
  (ref) =>
      delegationSenderId(DittoService.instance.dittoInstance?.deviceName ?? ''),
);

/// How many receipts sent to or from this device need a person.
final delegationTroubleCountProvider = StreamProvider.autoDispose<int>((ref) {
  final branchId = getIt<LocalStorage>().getBranchId();
  if (branchId == null) return Stream.value(0);
  final counts = StreamController<int>();
  var jobs = const <DelegationJob>[];
  void count() {
    final now = DateTime.now();
    counts.add(jobs.where((job) => needsAPerson(job, now)).length);
  }

  final sub = ref
      .watch(delegationStoreProvider)
      .watchTrouble(
        branchId: branchId,
        deviceId: getIt<LocalStorage>().getThisDeviceId() ?? '',
        sentFrom: ref.watch(delegationSenderProvider),
        since: DateTime.now().subtract(_sentFor),
      )
      .listen((all) {
        jobs = all;
        count();
        // The store has said why.
      }, onError: (Object _) {});
  // One nobody picks up only becomes trouble with time.
  final clock = Timer.periodic(const Duration(seconds: 30), (_) => count());
  ref.onDispose(() {
    clock.cancel();
    unawaited(sub.cancel());
    unawaited(counts.close());
  });
  return counts.stream;
});

/// Whether [job] went wrong, or still waits to be picked up after a minute.
@visibleForTesting
bool needsAPerson(DelegationJob job, DateTime now) {
  if (!job.isAskedFor) return true;
  final sentAt = DateTime.tryParse(job.sentAt);
  return sentAt != null && now.difference(sentAt) > const Duration(minutes: 1);
}

final delegationsProvider = StreamProvider.autoDispose<List<TransactionDelegation>>((
  ref,
) async* {
  final branchId = getIt<LocalStorage>().getBranchId();
  if (branchId == null) {
    talker.warning(
      '[delegation-ui] delegationsProvider: branchId is null — yielding empty',
    );
    yield [];
    return;
  }

  var deviceId = getIt<LocalStorage>().getThisDeviceId();
  // The web never registers a desktop device record (no id to wait for).
  if (deviceId == null && !kIsWeb && !Platform.isAndroid && !Platform.isIOS) {
    deviceId = await _waitForThisDeviceId();
    if (deviceId != null) {
      unawaited(ProxyService.cron.setupDelegationMonitoringIfNeeded());
    }
  }
  if (deviceId == null) {
    talker.warning(
      '[delegation-ui] delegationsProvider: thisDeviceId is null after wait '
      '(branchId=$branchId) — yielding empty. Desktop device registration may '
      'not have finished.',
    );
    yield [];
    return;
  }

  talker.info(
    '[delegation-ui] delegationsProvider params: '
    'branchId=$branchId '
    'thisDeviceId(onDeviceId)=$deviceId '
    'selectedDelegationDeviceId(setting)=${getIt<LocalStorage>().selectedDelegationDeviceId()} '
    'dittoReady=${ProxyService.ditto.isReady()}',
  );

  yield* ProxyService.getStrategy(
    Strategy.capella,
  ).delegationsStream(branchId: branchId, onDeviceId: deviceId);
});

class DelegationListScreen extends ConsumerStatefulWidget {
  const DelegationListScreen({super.key});

  @override
  ConsumerState<DelegationListScreen> createState() =>
      _DelegationListScreenState();
}

class _DelegationListScreenState extends ConsumerState<DelegationListScreen> {
  String _filterStatus = 'all';

  /// A device that sends its receipts away looks for those first.
  late bool _sentFromHere =
      DelegationMode.of(getIt<LocalStorage>()) != DelegationMode.printHere;
  final _opener = SentReceiptOpener();
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  String _searchQuery = '';

  /// Filter keys are delegation status wire values; labels are display-only.
  static List<(String, String)> _filters(FlipperAppLocalizations l10n) => [
    ('all', l10n.delegationFilterAll),
    ('failed', l10n.delegationStatusFailed),
    ('delegated', l10n.delegationStatusDelegated),
    ('completed', l10n.delegationStatusCompleted),
  ];

  @override
  void initState() {
    super.initState();
    _searchFocusNode.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  /// Opens [delegation] in the PDF app; null when there is no receipt yet.
  VoidCallback? _openPdfFor(TransactionDelegation delegation) {
    final step = DelegationStep.parse(delegation.step);
    final isFinished =
        delegation.status.startsWith('print_') ||
        // A person said RRA has that one; its reply never came back.
        (step?.isSigned ?? false) && step != DelegationStep.confirmed;
    return isFinished ? () => _opener.open(context, ref, delegation.id) : null;
  }

  /// What the refresh button of [delegation] does; null shows none.
  VoidCallback? _retryFor(TransactionDelegation delegation) {
    final mayBeSigned =
        delegation.step == DelegationStep.signUnknown.name ||
        // From an older version, which does not say where it failed.
        delegation.status == 'failed' &&
            (delegation.step ?? DelegationStep.sent.name) ==
                DelegationStep.sent.name;
    if (mayBeSigned) {
      return () => _checkWithRra(delegation);
    }
    // One that was signed but not printed only prints again.
    return delegation.status == 'failed' ||
            delegation.step == DelegationStep.printFailed.name
        ? () => _retryDelegation(delegation)
        : null;
  }

  Future<void> _checkWithRra(TransactionDelegation delegation) async {
    final message = await askWhetherRraHasIt(
      context,
      ref.read(delegationStoreProvider),
      delegation.id,
    );
    if (message == null || !mounted) return;
    showCustomSnackBarUtil(
      context,
      message,
      type: message == context.flipperL10n.delegationRetryError
          ? NotificationType.error
          : NotificationType.info,
    );
  }

  Future<void> _retryDelegation(TransactionDelegation delegation) async {
    final l10n = context.flipperL10n;
    var message = l10n.delegationRetryError;
    try {
      final store = ref.read(delegationStoreProvider);
      if (await store.retry(delegation.id)) {
        message = l10n.delegationRetryQueued;
      }
    } catch (e, s) {
      talker.error('[delegation-ui] retry not saved: $e', s);
    }
    if (!mounted) return;
    showCustomSnackBarUtil(
      context,
      message,
      type: message == l10n.delegationRetryError
          ? NotificationType.error
          : NotificationType.success,
    );
  }

  List<TransactionDelegation> _filterBySearch(
    List<TransactionDelegation> delegations,
  ) {
    final query = _searchQuery.trim();
    if (query.isEmpty) return delegations;

    final q = query.toLowerCase();
    return delegations.where((delegation) {
      final haystack = [
        DelegationHelpers.displayName(
          delegation.customerName,
          delegation.transactionId,
        ),
        delegation.receiptType,
        delegation.paymentType,
        DelegationHelpers.statusLabel(DelegationHelpers.statusOf(delegation)),
        DelegationHelpers.formatAmount(delegation.subTotal),
        DelegationHelpers.formatWhen(delegation.delegatedAt),
        delegation.transactionId,
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();
  }

  int _countForFilter(List<TransactionDelegation> bySearch, String filterKey) {
    if (filterKey == 'all') return bySearch.length;
    return bySearch
        .where((d) => DelegationHelpers.statusOf(d) == filterKey)
        .length;
  }

  List<TransactionDelegation> _applyStatusFilter(
    List<TransactionDelegation> bySearch,
  ) {
    if (_filterStatus == 'all') return bySearch;
    return bySearch
        .where((d) => DelegationHelpers.statusOf(d) == _filterStatus)
        .toList();
  }

  void _showAboutDialog() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: PosTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PosTokens.radiusLg),
        ),
        title: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: PosTokens.blueTint,
                borderRadius: BorderRadius.circular(PosTokens.radiusMd),
              ),
              child: const Icon(
                Icons.print_outlined,
                color: PosTokens.blue,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                context.flipperL10n.delegationAboutTitle,
                style: PosTokens.sectionTitle,
              ),
            ),
          ],
        ),
        content: Text(
          context.flipperL10n.delegationAboutBody,
          style: PosTokens.body.copyWith(height: 1.5, color: PosTokens.ink2),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              context.flipperL10n.delegationGotIt,
              style: PosTokens.bodyStrong.copyWith(color: PosTokens.blue),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final branchId = getIt<LocalStorage>().getBranchId();
    if (branchId == null) {
      return Scaffold(
        backgroundColor: PosTokens.posBg,
        body: Center(
          child: Text(
            context.flipperL10n.noBranchSelected,
            style: PosTokens.body.copyWith(color: PosTokens.ink2),
          ),
        ),
      );
    }

    final delegationsAsync = ref.watch(
      _sentFromHere ? sentDelegationsProvider : delegationsProvider,
    );

    return Scaffold(
      backgroundColor: PosTokens.posBg,
      body: Builder(
        builder: (context) {
          // The other tab has its own list to load. Until then, and when that
          // fails, everything around the list stays.
          final delegations = delegationsAsync.when(
            skipLoadingOnReload: false,
            data: (all) => all,
            loading: () => const <TransactionDelegation>[],
            error: (_, _) => const <TransactionDelegation>[],
          );
          final bySearch = _filterBySearch(delegations);
          final visible = [..._applyStatusFilter(bySearch)]
            ..sort((a, b) => b.delegatedAt.compareTo(a.delegatedAt));

          // Where each one went. Without the names the list still works.
          final computers = _sentFromHere
              ? ref.watch(devicesForBranchProvider(branchId: branchId)).value ??
                    const <Device>[]
              : const <Device>[];
          final names = {
            for (final computer in computers)
              computer.id: computerLabel(computer, computers),
          };

          return SingleChildScrollView(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxContentWidth),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 64),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Header(
                        visibleCount: visible.length,
                        onInfoPressed: _showAboutDialog,
                      ),
                      const SizedBox(height: 20),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SegmentedButton<bool>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            backgroundColor: PosTokens.surface,
                            foregroundColor: PosTokens.ink2,
                            selectedBackgroundColor: PosTokens.blueTint,
                            selectedForegroundColor: PosTokens.blue,
                            side: const BorderSide(color: PosTokens.line),
                            textStyle: PosTokens.bodyStrong,
                          ),
                          segments: [
                            for (final (sent, label) in [
                              (
                                false,
                                context.flipperL10n.delegationToPrintHere,
                              ),
                              (
                                true,
                                context.flipperL10n.delegationSentFromHere,
                              ),
                            ])
                              ButtonSegment(value: sent, label: Text(label)),
                          ],
                          selected: {_sentFromHere},
                          onSelectionChanged: (picked) =>
                              setState(() => _sentFromHere = picked.single),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SearchField(
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        onChanged: (value) =>
                            setState(() => _searchQuery = value),
                        onClear: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                        showClear: _searchQuery.isNotEmpty,
                      ),
                      const SizedBox(height: 20),
                      _FilterRow(
                        filters: _filters(context.flipperL10n),
                        activeFilter: _filterStatus,
                        countFor: (key) => _countForFilter(bySearch, key),
                        onFilterSelected: (key) =>
                            setState(() => _filterStatus = key),
                      ),
                      const SizedBox(height: 22),
                      delegationsAsync.when(
                        skipLoadingOnReload: false,
                        // One that failed is tried again; meanwhile it says why.
                        loading: () => delegationsAsync.hasError
                            ? _ListError(delegationsAsync.error!)
                            : const Center(
                                child: CircularProgressIndicator(
                                  color: PosTokens.blue,
                                ),
                              ),
                        error: (error, _) => _ListError(error),
                        data: (_) => visible.isEmpty
                            ? _EmptyState(
                                showDeviceHint:
                                    delegations.isEmpty &&
                                    _searchQuery.isEmpty &&
                                    _filterStatus == 'all',
                              )
                            : ListView.separated(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: visible.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 14),
                                itemBuilder: (context, index) =>
                                    _DelegationCard(
                                      delegation: visible[index],
                                      onRetry: _retryFor(visible[index]),
                                      onOpenPdf: _openPdfFor(visible[index]),
                                      sentTo:
                                          names[visible[index]
                                              .selectedDelegationDeviceId],
                                    ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.visibleCount, required this.onInfoPressed});

  final int visibleCount;
  final VoidCallback onInfoPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    // Split the sentence around the count so the number can be bolded while
    // translators keep control of word order.
    const countMarker = '\u0000';
    final subtitleParts = l10n
        .delegationHeaderSubtitle(countMarker)
        .split(countMarker);
    final subtitleBefore = subtitleParts.first;
    final subtitleAfter = subtitleParts.length > 1
        ? subtitleParts.sublist(1).join()
        : '';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.delegationTitle, style: PosTokens.pageTitle),
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  style: PosTokens.body.copyWith(color: PosTokens.ink2),
                  children: [
                    TextSpan(text: subtitleBefore),
                    TextSpan(
                      text: '$visibleCount',
                      style: PosTokens.bodyStrong,
                    ),
                    TextSpan(text: subtitleAfter),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        _IconButton(onPressed: onInfoPressed),
      ],
    );
  }
}

class _IconButton extends StatefulWidget {
  const _IconButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_IconButton> createState() => _IconButtonState();
}

class _IconButtonState extends State<_IconButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Material(
        color: _hovering ? PosTokens.surface2 : PosTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          side: BorderSide(
            color: _hovering ? PosTokens.lineStrong : PosTokens.line,
          ),
        ),
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(
              Icons.info_outline_rounded,
              size: 19,
              color: _hovering ? PosTokens.blue : PosTokens.ink2,
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    required this.showClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final bool showClear;

  @override
  Widget build(BuildContext context) {
    final focused = focusNode.hasFocus;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(PosTokens.radiusMd),
        boxShadow: focused
            ? const [BoxShadow(color: PosTokens.blueTint, spreadRadius: 3)]
            : null,
      ),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        style: PosTokens.body,
        decoration: InputDecoration(
          hintText: context.flipperL10n.delegationSearchHint,
          hintStyle: PosTokens.body.copyWith(color: PosTokens.ink3),
          filled: true,
          fillColor: focused ? PosTokens.surface : PosTokens.surface2,
          contentPadding: const EdgeInsets.fromLTRB(48, 12, 18, 12),
          prefixIcon: const Icon(
            Icons.search_rounded,
            size: 19,
            color: PosTokens.blue,
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 48),
          suffixIcon: showClear
              ? IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  color: PosTokens.ink3,
                  onPressed: onClear,
                )
              : null,
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(PosTokens.radiusMd),
            borderSide: const BorderSide(color: PosTokens.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(PosTokens.radiusMd),
            borderSide: const BorderSide(color: PosTokens.blue),
          ),
        ),
      ),
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({
    required this.filters,
    required this.activeFilter,
    required this.countFor,
    required this.onFilterSelected,
  });

  final List<(String, String)> filters;
  final String activeFilter;
  final int Function(String key) countFor;
  final ValueChanged<String> onFilterSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 10,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.filter_list_rounded,
              size: 17,
              color: PosTokens.ink2,
            ),
            const SizedBox(width: 8),
            Text(
              context.flipperL10n.delegationFilter,
              style: PosTokens.bodyStrong.copyWith(color: PosTokens.ink2),
            ),
            const SizedBox(width: 2),
          ],
        ),
        for (final (key, label) in filters)
          _FilterChip(
            label: label,
            count: countFor(key),
            isActive: activeFilter == key,
            onTap: () => onFilterSelected(key),
          ),
      ],
    );
  }
}

class _FilterChip extends StatefulWidget {
  const _FilterChip({
    required this.label,
    required this.count,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool isActive;
  final VoidCallback onTap;

  @override
  State<_FilterChip> createState() => _FilterChipState();
}

class _FilterChipState extends State<_FilterChip> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.isActive;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Material(
        color: active ? PosTokens.blue : PosTokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          side: BorderSide(
            color: active
                ? PosTokens.blue
                : (_hovering ? PosTokens.lineStrong : PosTokens.line),
          ),
        ),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.label,
                  style: PosTokens.bodyStrong.copyWith(
                    color: active ? Colors.white : PosTokens.ink2,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  constraints: const BoxConstraints(minWidth: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: active
                        ? Colors.white.withValues(alpha: 0.22)
                        : PosTokens.line,
                    borderRadius: BorderRadius.circular(PosTokens.radiusPill),
                  ),
                  child: Text(
                    '${widget.count}',
                    textAlign: TextAlign.center,
                    style: PosTokens.meta.copyWith(
                      fontWeight: FontWeight.w700,
                      color: active ? Colors.white : PosTokens.ink2,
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

class _DelegationCard extends StatefulWidget {
  const _DelegationCard({
    required this.delegation,
    this.onRetry,
    this.onOpenPdf,
    this.sentTo,
  });

  final TransactionDelegation delegation;
  final VoidCallback? onRetry;
  final VoidCallback? onOpenPdf;

  /// The computer it was sent to, when it was sent from here.
  final String? sentTo;

  @override
  State<_DelegationCard> createState() => _DelegationCardState();
}

class _DelegationCardState extends State<_DelegationCard> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final delegation = widget.delegation;
    final status = DelegationHelpers.statusOf(delegation);
    final l10n = context.flipperL10n;
    final reason = delegation.errorMessage?.trim() ?? '';
    // Finished without paper: amber, because the receipt itself is fine.
    final isPdfReady = status == 'failed' && widget.onOpenPdf != null;
    final tone = isPdfReady ? 'delegated' : status;
    final label = isPdfReady
        ? l10n.delegationPdfReady
        : DelegationHelpers.isPrinted(delegation)
        ? l10n.delegationPrinted
        : DelegationHelpers.statusLabel(status);
    final sentTo = widget.sentTo;
    final about = [
      DelegationHelpers.itemsOf(delegation),
      if (sentTo != null) l10n.delegationSentTo(sentTo),
    ].where((line) => line.isNotEmpty);
    final name = DelegationHelpers.displayName(
      delegation.customerName,
      delegation.transactionId,
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: AnimatedContainer(
        duration: PosTokens.hoverTransition,
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, _hovering ? -2 : 0, 0),
        decoration: BoxDecoration(
          color: PosTokens.surface,
          borderRadius: BorderRadius.circular(PosTokens.radiusLg),
          border: Border.all(color: PosTokens.line),
          boxShadow: _hovering ? PosTokens.shadow2 : PosTokens.shadow1,
        ),
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: DelegationHelpers.statusTint(tone),
                    borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                  ),
                  child: Icon(
                    isPdfReady
                        ? Icons.picture_as_pdf_outlined
                        : DelegationHelpers.statusIcon(status),
                    size: 22,
                    color: DelegationHelpers.statusColor(tone),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: PosTokens.bodyStrong),
                      for (final line in about) ...[
                        const SizedBox(height: 2),
                        Text(
                          line,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: PosTokens.body.copyWith(color: PosTokens.ink2),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(
                            Icons.schedule_rounded,
                            size: 14,
                            color: PosTokens.ink2,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            DelegationHelpers.formatWhen(
                              delegation.delegatedAt,
                            ),
                            style: PosTokens.body.copyWith(
                              color: PosTokens.ink2,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: DelegationHelpers.statusTint(tone),
                    borderRadius: BorderRadius.circular(PosTokens.radiusPill),
                  ),
                  child: Text(
                    label.toUpperCase(),
                    style: PosTokens.meta.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                      color: DelegationHelpers.statusColor(tone),
                    ),
                  ),
                ),
                if (widget.onRetry != null) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    color: PosTokens.blue,
                    tooltip: context.flipperL10n.delegationRetryTooltip,
                    onPressed: widget.onRetry,
                  ),
                ],
              ],
            ),
            if (status == 'failed' && reason.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                reason,
                style: PosTokens.body.copyWith(color: PosTokens.lossInk),
              ),
            ],
            if (widget.onOpenPdf != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: widget.onOpenPdf,
                  style: TextButton.styleFrom(
                    foregroundColor: PosTokens.blue,
                    textStyle: PosTokens.bodyStrong,
                  ),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: Text(context.flipperL10n.delegationOpenPdf),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              decoration: BoxDecoration(
                color: PosTokens.surface2,
                borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                border: Border.all(color: PosTokens.line),
              ),
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
              child: Column(
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final twoColumn = constraints.maxWidth >= 420;
                      final receipt = _DetailRow(
                        icon: Icons.receipt_long_outlined,
                        label: context.flipperL10n.delegationReceiptType,
                        value: delegation.receiptType,
                      );
                      final payment = _DetailRow(
                        icon: Icons.credit_card_outlined,
                        label: context.flipperL10n.payment,
                        value: delegation.paymentType,
                      );

                      if (twoColumn) {
                        return Row(
                          children: [
                            Expanded(child: receipt),
                            const SizedBox(width: 24),
                            Expanded(child: payment),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          receipt,
                          const SizedBox(height: 12),
                          payment,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: PosTokens.line)),
                    ),
                    padding: const EdgeInsets.only(top: 12),
                    child: _DetailRow(
                      icon: Icons.payments_outlined,
                      label: context.flipperL10n.amount,
                      value: DelegationHelpers.formatAmount(
                        delegation.subTotal,
                      ),
                      iconColor: PosTokens.blue,
                      valueStyle: PosTokens.sectionTitle,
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
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    this.iconColor,
    this.valueStyle,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? iconColor;
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 17, color: iconColor ?? PosTokens.ink3),
        const SizedBox(width: 9),
        Text(
          label,
          style: PosTokens.bodyStrong.copyWith(color: PosTokens.ink2),
        ),
        const Spacer(),
        Text(value, style: valueStyle ?? PosTokens.bodyStrong),
      ],
    );
  }
}

class _ListError extends StatelessWidget {
  const _ListError(this.error);

  final Object error;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      context.flipperL10n.errorWithValue('$error'),
      style: PosTokens.body.copyWith(color: PosTokens.lossInk),
    ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.showDeviceHint});

  final bool showDeviceHint;

  @override
  Widget build(BuildContext context) {
    final thisDeviceId = getIt<LocalStorage>().getThisDeviceId();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 64),
      decoration: BoxDecoration(
        color: PosTokens.surface,
        borderRadius: BorderRadius.circular(PosTokens.radiusLg),
        border: Border.all(color: PosTokens.line),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: PosTokens.blueTint,
              borderRadius: BorderRadius.circular(PosTokens.radiusLg),
            ),
            child: const Icon(
              Icons.search_rounded,
              size: 26,
              color: PosTokens.blue,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            context.flipperL10n.delegationEmptyTitle,
            style: PosTokens.sectionTitle,
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Text(
              showDeviceHint
                  ? context.flipperL10n.delegationEmptyDeviceHint
                  : context.flipperL10n.delegationEmptyFilterHint,
              textAlign: TextAlign.center,
              style: PosTokens.body.copyWith(color: PosTokens.ink2),
            ),
          ),
          if (showDeviceHint && thisDeviceId != null) ...[
            const SizedBox(height: 16),
            SelectableText(
              thisDeviceId,
              textAlign: TextAlign.center,
              style: FlipperFonts.mono(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: PosTokens.ink1,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
